require "rails_helper"

# Races between the purger and live requests. These need a second database connection
# that sees committed rows, so transactional tests are off and each example cleans up
# after itself.
RSpec.describe AnonymousCheckoutPurger, "concurrency" do
  include ActiveSupport::Testing::TimeHelpers

  self.use_transactional_tests = false

  let(:now) { Time.zone.parse("2026-12-11 12:00") }
  let(:created_checkout_ids) { [] }
  let(:created_user_ids) { [] }
  let(:created_catalog) { [] }

  after do
    [Requestable, Unavailable, NoLongerAvailable].each { |m| m.where(checkout_id: created_checkout_ids).delete_all }
    Checkout.where(id: created_checkout_ids).delete_all
    User.where(id: created_user_ids).delete_all
    created_catalog.reverse_each(&:delete)
  end

  def preparation
    @preparation ||= begin
      collection = FactoryBot.create(:collection).tap { |r| created_catalog << r }
      item = FactoryBot.create(:item, collection: collection).tap { |r| created_catalog << r }
      FactoryBot.create(:preparation, item: item).tap { |r| created_catalog << r }
    end
  end

  # One entry of each cart-entry model, as the cart pages create them.
  def add_entry(cart, model)
    case model.name
    when "Requestable"
      cart.requestables.create!(preparation: preparation, item: preparation.item, count: 1,
                                preparation_type: preparation.prep_type, item_name: preparation.item.name,
                                collection: preparation.item.collection.division)
    when "Unavailable"
      cart.unavailables.create!(item: preparation.item, preparation_type: preparation.prep_type)
    when "NoLongerAvailable"
      cart.no_longer_availables.create!(item_name: "x", preparation_type: "y")
    end
  end

  # A normal, callback-running change, as the cart pages make them.
  def change_entry(entry, action)
    case action
    when :destroy then entry.destroy
    when :update
      attribute = entry.is_a?(Requestable) ? { count: 2 } : { preparation_type: "changed" }
      entry.update(attribute)
    end
  end

  def old_checkout(age)
    travel_to(now - age) { Checkout.create! }.tap { |c| created_checkout_ids << c.id }
  end

  # Runs the block on its own connection in another thread.
  def in_other_connection(&block)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection(&block) }
  end

  # Calls the block once, right after the purger has locked a batch that contains
  # checkout_id, while the purger still holds those locks.
  def after_purger_locks(checkout_id, &block)
    fired = false
    allow_any_instance_of(ActiveRecord::Relation).to receive(:lock).and_wrap_original do |lock, *args|
      locked = lock.call(*args)
      allow(locked).to receive(:pluck).and_wrap_original do |pluck, *pluck_args|
        pluck.call(*pluck_args).tap do |ids|
          next if fired || !ids.include?(checkout_id)

          fired = true
          block.call
        end
      end
      locked
    end
  end

  def wait_until_blocked_on_lock(pid)
    deadline = Time.now + 5
    until ActiveRecord::Base.connection.select_value(
      "SELECT wait_event_type FROM pg_stat_activity WHERE pid = #{Integer(pid)}"
    ) == "Lock"
      raise "visitor request never waited on a lock" if Time.now > deadline

      Kernel.sleep 0.01
    end
  end

  it "does not delete a cart that a concurrent sign-in is assigning to a user" do
    cart = old_checkout(2.days)
    user = FactoryBot.create(:user).tap { |u| created_user_ids << u.id }
    assigned = Queue.new
    purged = Queue.new

    # Same write as initialize_checkout, held open until the purger has run.
    sign_in = in_other_connection do
      Checkout.transaction do
        Checkout.where(id: cart.id).update_all(user_id: user.id)
        assigned << true
        purged.pop(timeout: 5)
      end
    end

    assigned.pop(timeout: 5)
    described_class.call(now: now)
    purged << true
    sign_in.join(5)

    expect(Checkout.find_by(id: cart.id)&.user_id).to eq(user.id)
  end

  it "re-checks activity after locking, so an entry change committed in between keeps the cart" do
    cart = old_checkout(45.days)
    entry = travel_to(now - 45.days) { cart.no_longer_availables.create!(item_name: "x") }
    cart.update_column(:updated_at, now - 45.days)

    # Right after the candidates are locked, another request refreshes the entry the
    # way a legacy write would: without touching (or locking) the checkout row.
    allow_any_instance_of(ActiveRecord::Relation).to receive(:lock).and_wrap_original do |lock, *args|
      locked = lock.call(*args)
      allow(locked).to receive(:pluck).and_wrap_original do |pluck, *pluck_args|
        pluck.call(*pluck_args).tap do |ids|
          next unless ids.include?(cart.id)

          in_other_connection { entry.update_column(:updated_at, now - 1.hour) }.join(5)
        end
      end
      locked
    end

    described_class.call(now: now)

    expect(Checkout.exists?(cart.id)).to be(true)
    expect(NoLongerAvailable.exists?(entry.id)).to be(true)
  end

  # The visitor's change starts while the purger holds the checkout lock and is about
  # to delete entries. Locking the entry first and the checkout second (the touch)
  # would deadlock with the purger, and PostgreSQL would abort one side.
  [Requestable, Unavailable, NoLongerAvailable].each do |model|
    %i[update destroy].each do |action|
      it "does not deadlock with a concurrent #{model.name} #{action}" do
        cart = old_checkout(31.days)
        entry = travel_to(now - 31.days) { add_entry(cart, model) }
        visitor_error = nil
        visitor = nil

        after_purger_locks(cart.id) do
          pid = Queue.new
          visitor = in_other_connection do
            pid << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
            change_entry(model.find(entry.id), action)
          rescue => e
            visitor_error = e
          end
          wait_until_blocked_on_lock(pid.pop(timeout: 5))
        end

        expect { described_class.call(now: now) }.not_to raise_error
        expect(visitor.join(10)).to be_truthy
        expect(visitor_error).to be_nil
        expect(Checkout.exists?(cart.id)).to be(false)
        expect(model.exists?(entry.id)).to be(false)
      end
    end

    # The visitor's request loaded the cart (initialize_checkout) before the purger
    # deleted it, and now adds an entry. The insert must not reach the database: it
    # would fail on the foreign key and surface as an HTTP 500. Instead the create
    # raises Checkout::Gone, which the controller handles by starting a new cart.
    it "stops a concurrent #{model.name} create with Checkout::Gone instead of a foreign key error" do
      cart = old_checkout(31.days)
      travel_to(now - 31.days) { add_entry(cart, model) }
      loaded_cart = Checkout.find(cart.id)
      visitor_error = nil
      visitor = nil

      after_purger_locks(cart.id) do
        pid = Queue.new
        visitor = in_other_connection do
          pid << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
          add_entry(loaded_cart, model)
        rescue => e
          visitor_error = e
        end
        wait_until_blocked_on_lock(pid.pop(timeout: 5))
      end

      expect { described_class.call(now: now) }.not_to raise_error
      expect(visitor.join(10)).to be_truthy
      expect(visitor_error).to be_a(Checkout::Gone)
      expect(Checkout.exists?(cart.id)).to be(false)
      expect(model.where(checkout_id: cart.id)).to be_empty
    end
  end
end
