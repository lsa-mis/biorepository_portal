# Deletes anonymous checkouts (no user) that nobody is using anymore.
#
# Anonymous carts are only reachable through the browser session cookie, which ends
# with the browser session. checkouts.updated_at is the cart's last activity: cart
# entries touch their checkout whenever they are added, changed or removed.
#
# - Empty anonymous checkouts are deleted after EMPTY_AFTER without activity.
# - Anonymous checkouts with items are deleted after ABANDONED_AFTER without activity.
#
# Run daily by `rake checkouts:purge_anonymous`.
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

  def anonymous_inactive_since(cutoff)
    Checkout.where(user_id: nil, updated_at: ...cutoff)
  end

  def empty_checkouts
    anonymous_inactive_since(@now - EMPTY_AFTER)
      .where.missing(:requestables, :unavailables, :no_longer_availables)
  end

  def abandoned_checkouts
    anonymous_inactive_since(@now - ABANDONED_AFTER)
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
