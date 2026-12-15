# A row in a cart: Requestable, Unavailable or NoLongerAvailable.
#
# Every change to an entry counts as cart activity, so the entry touches its checkout
# (AnonymousCheckoutPurger reads checkouts.updated_at as the cart's last activity).
#
# Lock order: checkout row first, then entry rows. The purger locks checkouts and then
# deletes their entries. Without the lock below, an update or destroy would lock the
# entry row first (its own UPDATE/DELETE) and the checkout second (the touch), and the
# two could deadlock. Code that changes entries without callbacks (delete_all,
# update_all, insert_all) on a cart the purger may delete must lock the checkout first
# as well, with Checkout.lock_for_entry_changes.
module CheckoutEntry
  extend ActiveSupport::Concern

  included do
    belongs_to :checkout, touch: true

    # Both run inside the save/destroy transaction, before the entry's own SQL.
    before_save :lock_checkout_for_entry_change, if: :has_changes_to_save?
    before_destroy :lock_checkout_for_entry_change, prepend: true
  end

  private

  def lock_checkout_for_entry_change
    # A checkout_id change touches both the old and the new checkout.
    locked_ids = Checkout.lock_for_entry_changes([checkout_id_in_database, checkout_id])

    # Writing a row that points at a deleted checkout would fail on the foreign key.
    # Raise a specific error before the INSERT/UPDATE instead, so callers can recover.
    # (An update or destroy of an existing entry needs no check: if its checkout is
    # gone, the purger deleted the entry too, and the statement changes nothing.)
    writes_checkout_id = new_record? || will_save_change_to_checkout_id?
    raise Checkout::Gone, checkout_id if writes_checkout_id && !locked_ids.include?(checkout_id)
  end
end
