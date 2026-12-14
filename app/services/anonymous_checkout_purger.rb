# Deletes checkouts that no signed-in user owns and that nobody can return to.
#
# Before checkouts were created lazily, every cookieless (bot) request created one,
# so production has a large backlog of empty anonymous checkouts. After this change,
# new anonymous checkouts only appear when a visitor adds something to the cart.
#
# Expiry is based on the cart's last activity, not its age: a visitor who keeps one
# browser session for weeks and adds items today must keep the cart. Requestable,
# Unavailable and NoLongerAvailable touch their checkout, so checkouts.updated_at
# moves whenever a cart entry is added, changed or removed.
#
# - Empty anonymous checkouts are deleted after EMPTY_AFTER without activity.
# - Anonymous checkouts with items are deleted after ABANDONED_AFTER without activity.
#   Anonymous visitors can't send loan requests, so nothing else refers to these rows.
class AnonymousCheckoutPurger
  EMPTY_AFTER = 1.day
  ABANDONED_AFTER = 30.days
  BATCH_SIZE = 5_000
  # Cart rows that touch their checkout. Each one counts as cart activity.
  CART_ENTRY_MODELS = [Requestable, Unavailable, NoLongerAvailable].freeze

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
    inactive_since(@now - EMPTY_AFTER)
      .where.missing(:requestables, :unavailables, :no_longer_availables)
  end

  def abandoned_checkouts
    inactive_since(@now - ABANDONED_AFTER)
  end

  # No checkout change and no cart-entry change since the cutoff. The cart-entry
  # checks also cover carts edited before these models started touching their checkout.
  def inactive_since(cutoff)
    CART_ENTRY_MODELS.reduce(anonymous.where(updated_at: ...cutoff)) do |scope, model|
      scope.where.not(id: model.where(updated_at: cutoff..).select(:checkout_id))
    end
  end

  def purge(scope)
    deleted = 0
    loop do
      batch = purge_batch(scope)
      break if batch.nil?

      deleted += batch
    end
    deleted
  end

  # Deletes one batch. Returns the number of checkouts deleted, or nil when no
  # candidates are left.
  #
  # Candidates are locked before anything is deleted. While a checkout row is locked,
  # a sign-in can't assign it to a user, a cart entry can't touch it, and no entry can
  # be inserted for it, because the foreign key check needs a lock on the row too.
  # SKIP LOCKED leaves rows that a request is changing right now for a later run.
  #
  # Locking checkouts before deleting their entries is the app-wide lock order (see
  # CheckoutEntry). Entry updates and destroys lock their checkout first too, so they
  # wait for this batch instead of deadlocking with it.
  #
  # The second query re-checks eligibility for the locked rows. In READ COMMITTED it
  # sees everything committed before the locks were taken, including entry changes
  # the first query's subqueries missed.
  def purge_batch(scope)
    Checkout.transaction do
      locked_ids = scope.limit(BATCH_SIZE).lock("FOR UPDATE OF checkouts SKIP LOCKED").pluck(:id)
      next nil if locked_ids.empty?

      ids = scope.where(id: locked_ids).pluck(:id)
      next 0 if ids.empty?

      Requestable.where(checkout_id: ids).delete_all
      Unavailable.where(checkout_id: ids).delete_all
      NoLongerAvailable.where(checkout_id: ids).delete_all
      Checkout.where(id: ids).delete_all
    end
  end
end
