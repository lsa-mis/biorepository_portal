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

  it "never touches checkouts that belong to a user" do
    user_checkout = at(400.days) { create_checkout(user: FactoryBot.create(:user)).tap { |c| add_item(c) } }

    purge
    expect(Checkout.exists?(user_checkout.id)).to be(true)
    expect(user_checkout.requestables.count).to eq(1)
  end
end
