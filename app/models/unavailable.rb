# == Schema Information
#
# Table name: unavailables
# Database name: primary
#
#  id               :bigint           not null, primary key
#  preparation_type :string
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  checkout_id      :bigint           not null
#  item_id          :bigint           not null
#
# Indexes
#
#  index_unavailables_on_checkout_id  (checkout_id)
#  index_unavailables_on_item_id      (item_id)
#
# Foreign Keys
#
#  fk_rails_...  (checkout_id => checkouts.id)
#  fk_rails_...  (item_id => items.id) ON DELETE => cascade
#
class Unavailable < ApplicationRecord
  belongs_to :item, optional: true
  # touch: any change to a cart entry counts as cart activity (checkouts.updated_at),
  # which AnonymousCheckoutPurger uses to find abandoned carts.
  belongs_to :checkout, touch: true
end
