require "rails_helper"

RSpec.describe AnonymousCheckoutPurger do
  include ActiveSupport::Testing::TimeHelpers

  let(:now) { Time.zone.parse("2026-12-11 12:00") }
  let(:collection) { FactoryBot.create(:collection) }
  let(:item) { FactoryBot.create(:item, collection: collection) }
  let(:preparation) { FactoryBot.create(:preparation, item: item) }

  # Each record is written "at" a point in the past, so created_at and updated_at
  # are both set the way real activity would set them.
  def at(time_ago, &block)
    travel_to(now - time_ago, &block)
  end

  def create_checkout(user: nil)
    Checkout.create!(user: user)
  end

  def add_item(checkout)
    checkout.requestables.create!(preparation: preparation, item: item, count: 1,
                                  preparation_type: preparation.prep_type, item_name: item.name,
                                  collection: collection.division)
  end

  def purge
    described_class.call(now: now)
  end

  it "deletes empty anonymous checkouts inactive for more than a day" do
    old_empty = at(2.days) { create_checkout }
    fresh_empty = at(1.hour) { create_checkout }

    expect(purge[:empty]).to be >= 1
    expect(Checkout.exists?(old_empty.id)).to be(false)
    expect(Checkout.exists?(fresh_empty.id)).to be(true)
  end

  it "deletes anonymous carts with no activity for 30 days, together with their items" do
    abandoned = at(31.days) { create_checkout.tap { |c| add_item(c) } }

    expect(purge[:abandoned]).to be >= 1
    expect(Checkout.exists?(abandoned.id)).to be(false)
    expect(Requestable.where(checkout_id: abandoned.id)).to be_empty
  end

  it "keeps a long-lived anonymous cart that had an item added recently" do
    long_lived = at(45.days) { create_checkout }
    at(1.hour) { add_item(long_lived) }

    purge
    expect(Checkout.exists?(long_lived.id)).to be(true)
    expect(long_lived.requestables.count).to eq(1)
  end

  it "keeps a long-lived anonymous cart that had an item removed recently" do
    long_lived = at(45.days) { create_checkout }
    first, second = at(40.days) { [add_item(long_lived), add_item(long_lived)] }
    at(1.hour) { first.destroy }

    purge
    expect(Checkout.exists?(long_lived.id)).to be(true)
    expect(Requestable.exists?(second.id)).to be(true)
  end

  it "keeps a cart whose item changed recently even if the checkout row was never touched" do
    # Carts edited before Requestable touched its checkout.
    old_cart = at(45.days) { create_checkout.tap { |c| add_item(c) } }
    old_cart.update_column(:updated_at, now - 45.days)
    at(1.day) { old_cart.requestables.first.update_column(:updated_at, Time.current) }

    purge
    expect(Checkout.exists?(old_cart.id)).to be(true)
  end

  it "bumps the checkout's last activity when its items change" do
    cart = at(10.days) { create_checkout }
    at(1.hour) { add_item(cart) }

    expect(cart.reload.updated_at).to be_within(1.second).of(now - 1.hour)
  end

  it "keeps a long-lived cart that had an unavailable entry removed recently" do
    cart = at(45.days) { create_checkout }
    first, second = at(40.days) { Array.new(2) { cart.unavailables.create!(item: item, preparation_type: "x") } }
    at(1.hour) { first.destroy }

    purge
    expect(Checkout.exists?(cart.id)).to be(true)
    expect(Unavailable.exists?(second.id)).to be(true)
  end

  it "keeps a long-lived cart that had a no-longer-available entry removed recently" do
    cart = at(45.days) { create_checkout }
    first, second = at(40.days) { Array.new(2) { cart.no_longer_availables.create!(item_name: "x") } }
    at(1.hour) { first.destroy }

    purge
    expect(Checkout.exists?(cart.id)).to be(true)
    expect(NoLongerAvailable.exists?(second.id)).to be(true)
  end

  it "keeps a cart whose unavailable or no-longer-available entry changed recently even if the checkout row was never touched" do
    # Carts edited before these models touched their checkout.
    unavailable_cart = at(45.days) { create_checkout.tap { |c| c.unavailables.create!(item: item) } }
    gone_cart = at(45.days) { create_checkout.tap { |c| c.no_longer_availables.create!(item_name: "x") } }
    [unavailable_cart, gone_cart].each { |c| c.update_column(:updated_at, now - 45.days) }
    at(1.day) do
      unavailable_cart.unavailables.first.update_column(:updated_at, Time.current)
      gone_cart.no_longer_availables.first.update_column(:updated_at, Time.current)
    end

    purge
    expect(Checkout.exists?(unavailable_cart.id)).to be(true)
    expect(Checkout.exists?(gone_cart.id)).to be(true)
  end

  it "still deletes abandoned carts that hold only unavailable entries" do
    cart = at(31.days) do
      create_checkout.tap do |c|
        c.unavailables.create!(item: item)
        c.no_longer_availables.create!(item_name: "x")
      end
    end

    purge
    expect(Checkout.exists?(cart.id)).to be(false)
    expect(Unavailable.where(checkout_id: cart.id)).to be_empty
    expect(NoLongerAvailable.where(checkout_id: cart.id)).to be_empty
  end

  it "never touches checkouts that belong to a user" do
    user_checkout = at(400.days) { create_checkout(user: FactoryBot.create(:user)).tap { |c| add_item(c) } }

    purge
    expect(Checkout.exists?(user_checkout.id)).to be(true)
    expect(user_checkout.requestables.count).to eq(1)
  end
end
