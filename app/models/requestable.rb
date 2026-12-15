# == Schema Information
#
# Table name: requestables
# Database name: primary
#
#  id               :bigint           not null, primary key
#  collection       :string
#  count            :integer
#  item_name        :string
#  loan_request     :boolean          default(TRUE), not null
#  preparation_type :string
#  saved_for_later  :boolean          default(FALSE), not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  checkout_id      :bigint           not null
#  item_id          :bigint
#  preparation_id   :bigint
#
# Indexes
#
#  index_requestables_on_checkout_id     (checkout_id)
#  index_requestables_on_item_id         (item_id)
#  index_requestables_on_preparation_id  (preparation_id)
#
# Foreign Keys
#
#  fk_rails_...                   (checkout_id => checkouts.id)
#  fk_rails_...                   (preparation_id => preparations.id) ON DELETE => nullify
#  fk_rails_requestables_item_id  (item_id => items.id) ON DELETE => nullify
#
class Requestable < ApplicationRecord
  belongs_to :preparation, optional: true
  belongs_to :item, optional: true
  # touch: any change to a cart entry counts as cart activity (checkouts.updated_at),
  # which AnonymousCheckoutPurger uses to find abandoned carts.
  belongs_to :checkout, touch: true

  # Items the user moved out of the active cart into "Saved for Later."
  scope :saved_for_later, -> { where(saved_for_later: true) }

  # Loan-requestable cart items only. Excludes saved items, unlinked items,
  # and items from collections that only allow information requests.
  scope :active, -> {
    joins(item: :collection)
      .where(saved_for_later: false, collections: { no_loan_requests: false })
      .where.not(preparation_id: nil)
      .where.not(item_id: nil)
  }

  # All active cart items, including information-request-only items.
  # Excludes saved items and unlinked items.
  scope :active_in_checkout, -> { where(saved_for_later: false).where.not(preparation_id: nil).where.not(item_id: nil) }

  # All active cart items that still have preparation inventory.
  scope :available_in_cart, -> { active_in_checkout.joins(:preparation).where("preparations.count > 0") }

  def active?
    return false if saved_for_later

    preparation_id.present? && item_id.present? && !item&.collection&.no_loan_requests?
  end

  def active_in_checkout?
    return false if saved_for_later

    preparation_id.present? && item_id.present?
  end

end
