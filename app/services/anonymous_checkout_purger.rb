# Deletes checkouts that no signed-in user owns and that nobody can return to.
#
# Before checkouts were created lazily, every cookieless (bot) request created one,
# so production has a large backlog of empty anonymous checkouts. After this change,
# new anonymous checkouts only appear when a visitor adds something to the cart.
#
# - Empty anonymous checkouts are deleted after EMPTY_AFTER.
# - Anonymous checkouts with items are deleted after ABANDONED_AFTER. The session cookie
#   has no expiry and ends with the browser session, so a cart this old is abandoned.
#   Anonymous visitors can't send loan requests, so nothing else refers to these rows.
class AnonymousCheckoutPurger
  EMPTY_AFTER = 1.day
  ABANDONED_AFTER = 30.days
  BATCH_SIZE = 5_000

  def self.call(now: Time.current)
    new(now).call
  end

  def initialize(now)
    @now = now
  end

  def call
    { empty: purge(empty_checkouts), abandoned: purge(abandoned_checkouts) }
  end

  private

  def anonymous
    Checkout.where(user_id: nil)
  end

  def empty_checkouts
    anonymous.where(created_at: ...(@now - EMPTY_AFTER))
             .where.missing(:requestables, :unavailables, :no_longer_availables)
  end

  def abandoned_checkouts
    anonymous.where(created_at: ...(@now - ABANDONED_AFTER))
  end

  def purge(scope)
    deleted = 0
    loop do
      ids = scope.limit(BATCH_SIZE).pluck(:id)
      break if ids.empty?

      Checkout.transaction do
        Requestable.where(checkout_id: ids).delete_all
        Unavailable.where(checkout_id: ids).delete_all
        NoLongerAvailable.where(checkout_id: ids).delete_all
        deleted += Checkout.where(id: ids).delete_all
      end
    end
    deleted
  end
end
