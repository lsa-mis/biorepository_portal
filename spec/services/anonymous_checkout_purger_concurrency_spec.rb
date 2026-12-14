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

  after do
    NoLongerAvailable.where(checkout_id: created_checkout_ids).delete_all
    Checkout.where(id: created_checkout_ids).delete_all
    User.where(id: created_user_ids).delete_all
  end

  def old_checkout(age)
    travel_to(now - age) { Checkout.create! }.tap { |c| created_checkout_ids << c.id }
  end

  # Runs the block on its own connection in another thread.
  def in_other_connection(&block)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection(&block) }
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
end
