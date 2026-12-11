require "rails_helper"

RSpec.describe AnonymousCheckoutPurger do
  let(:now) { Time.zone.parse("2026-12-11 12:00") }
  let(:collection) { FactoryBot.create(:collection) }
  let(:item) { FactoryBot.create(:item, collection: collection) }
  let(:preparation) { FactoryBot.create(:preparation, item: item) }

  def checkout(age:, user: nil, with_item: false)
    Checkout.create!(user: user, created_at: now - age).tap do |c|
      next unless with_item

      c.requestables.create!(preparation: preparation, item: item, count: 1,
                             preparation_type: preparation.prep_type, item_name: item.name,
                             collection: collection.division)
    end
  end

  it "deletes empty anonymous checkouts older than a day" do
    old_empty = checkout(age: 2.days)
    fresh_empty = checkout(age: 1.hour)

    expect(described_class.call(now: now)[:empty]).to be >= 1
    expect(Checkout.exists?(old_empty.id)).to be(false)
    expect(Checkout.exists?(fresh_empty.id)).to be(true)
  end

  it "keeps recent anonymous carts and deletes abandoned ones with their items" do
    recent_cart = checkout(age: 5.days, with_item: true)
    abandoned_cart = checkout(age: 31.days, with_item: true)

    expect(described_class.call(now: now)[:abandoned]).to be >= 1
    expect(Checkout.exists?(recent_cart.id)).to be(true)
    expect(Checkout.exists?(abandoned_cart.id)).to be(false)
    expect(Requestable.where(checkout_id: abandoned_cart.id)).to be_empty
  end

  it "never touches checkouts that belong to a user" do
    user_checkout = checkout(age: 400.days, user: FactoryBot.create(:user), with_item: true)

    described_class.call(now: now)
    expect(Checkout.exists?(user_checkout.id)).to be(true)
    expect(user_checkout.requestables.count).to eq(1)
  end
end
