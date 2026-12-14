# == Schema Information
#
# Table name: checkouts
# Database name: primary
#
#  id         :bigint           not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint
#
# Indexes
#
#  index_checkouts_on_user_id  (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class Checkout < ApplicationRecord
  has_many :requestables
  has_many :preparations, through: :requestables
  has_many :unavailables
  has_many :items, through: :unavailables
  has_many :no_longer_availables

  belongs_to :user, optional: true

  # Locks checkout rows (FOR UPDATE, in id order) before their entries change, so the
  # lock order matches AnonymousCheckoutPurger: checkout first, then entries. Call it
  # inside the transaction that changes the entries. See CheckoutEntry.
  def self.lock_for_entry_changes(ids)
    ids = Array(ids).compact.uniq.sort
    return if ids.empty?

    raise "Checkout.lock_for_entry_changes must run inside a transaction" unless connection.transaction_open?

    where(id: ids).order(:id).lock.pluck(:id)
  end

end
