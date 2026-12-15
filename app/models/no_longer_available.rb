# == Schema Information
#
# Table name: no_longer_availables
# Database name: primary
#
#  id               :bigint           not null, primary key
#  collection       :string
#  item_name        :string
#  preparation_type :string
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  checkout_id      :bigint           not null
#
# Indexes
#
#  index_no_longer_availables_on_checkout_id  (checkout_id)
#
# Foreign Keys
#
#  fk_rails_...  (checkout_id => checkouts.id)
#
class NoLongerAvailable < ApplicationRecord
  # touch: any change to a cart entry counts as cart activity (checkouts.updated_at),
  # which AnonymousCheckoutPurger uses to find abandoned carts.
  belongs_to :checkout, touch: true
end
