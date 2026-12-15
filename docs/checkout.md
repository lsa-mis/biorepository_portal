# Checkout: how the cart works

This document follows a cart from the first "add" to the moment a loan request empties it. It covers what each action changes in the database, how unavailable items are handled, what information and loan requests do to the cart, and how abandoned anonymous carts are cleaned up.

Code references are relative to the repository root.

## Contents

1. [Data model](#1-data-model)
2. [Whose checkout is it?](#2-whose-checkout-is-it)
3. [Adding items](#3-adding-items)
4. [Changing and removing items](#4-changing-and-removing-items)
5. [Unavailable and no-longer-available items](#5-unavailable-and-no-longer-available-items)
6. [Information requests](#6-information-requests)
7. [Loan requests](#7-loan-requests)
8. [Cleaning up anonymous carts](#8-cleaning-up-anonymous-carts)
9. [Rules for code that changes a cart](#9-rules-for-code-that-changes-a-cart)
10. [Known gaps](#10-known-gaps)
11. [Code map](#11-code-map)

---

## 1. Data model

A **checkout** is the cart. It holds three kinds of rows, called *cart entries*:

| Model | Table | What it is | Shown on the checkout page as |
|---|---|---|---|
| `Requestable` | `requestables` | A preparation the visitor wants, with a count | The cart itself, or "Saved for Later" |
| `Unavailable` | `unavailables` | A preparation that was in the cart but now has no stock (or was replaced) | "Temporarily Unavailable" |
| `NoLongerAvailable` | `no_longer_availables` | An item that was in the cart but has been deleted from the portal | "No Longer Available" |

```
users 1 ── 0..1 checkouts 1 ──┬── * requestables ──> preparation (nullable), item (nullable)
          (user_id nullable)  ├── * unavailables  ──> item
                              └── * no_longer_availables (text snapshot only)
```

Important columns:

- `checkouts.user_id` is `NULL` for anonymous visitors. A user has at most one checkout (`User has_one :checkout`).
- `checkouts.updated_at` is the cart's **last activity**. Every cart entry touches its checkout on create, update and destroy (see [`CheckoutEntry`](../app/models/concerns/checkout_entry.rb)). The anonymous-cart purger relies on this.
- `requestables.preparation_id` and `requestables.item_id` are nullable, and the database sets them to `NULL` when the preparation or item is deleted (`on_delete: :nullify`). The requestable also stores a text snapshot (`item_name`, `preparation_type`, `collection`) so the cart can still describe what it was.
- `requestables.saved_for_later` moves a row between the cart and the "Saved for Later" list.
- `requestables.count` is how many units of the preparation are requested.
- `unavailables.item_id` cascades: deleting an item deletes its `Unavailable` rows.
- `requestables.loan_request` exists in the schema but is not used by the code.

### Requestable scopes

Defined in [`requestable.rb`](../app/models/requestable.rb). They decide where a row shows up.

| Scope | Rows | Used for |
|---|---|---|
| `active_in_checkout` | not saved for later, and both `preparation_id` and `item_id` present | The cart lists on the checkout page; information requests |
| `active` | `active_in_checkout`, and the item's collection accepts loan requests | Loan requests |
| `available_in_cart` | `active_in_checkout`, and the preparation's `count > 0` | The number next to "Checkout" in the navbar |
| `saved_for_later` | `saved_for_later = true` | The "Saved for Later" list |

### States of a requestable

```mermaid
stateDiagram-v2
    [*] --> InCart: Add (checkout/add)
    InCart --> SavedForLater: Save for Later
    SavedForLater --> InCart: Move to Checkout
    InCart --> InCart: Change count
    InCart --> [*]: Remove / count set to 0
    SavedForLater --> [*]: Remove
    InCart --> [*]: Loan request sent\n(loanable items only)
    InCart --> Unavailable: Availability check finds\nno stock or no preparation
    InCart --> NoLongerAvailable: Availability check finds\nthe item deleted
    Unavailable --> [*]: Remove, or the preparation\nis back and re-added
    NoLongerAvailable --> [*]: Remove
```

When a requestable becomes unavailable, it is **deleted** and an `Unavailable` or `NoLongerAvailable` row is created in its place. They are separate records, not a status flag.

---

## 2. Whose checkout is it?

All of this happens in `initialize_checkout`, a `before_action` in [`application_controller.rb`](../app/controllers/application_controller.rb) that runs on every HTML request.

### Anonymous visitors

- The checkout id lives in the Rails session cookie (`session[:checkout_id]`).
- A visitor without a checkout gets an **unsaved** `Checkout.new`. Nothing is written to the database just for viewing pages. This keeps bots, which usually send no cookie, from creating a row on every request.
- The checkout is saved the first time something is added, through `persist_checkout!`. Only then is `session[:checkout_id]` set.
- The session cookie has no expiry date. It ends when the browser session ends, and after that nobody can reach the cart again. Section 8 explains how those carts are removed.

### Signing in

Devise's `after_sign_in_path_for` sets `session[:merge_checkouts] = true`. On the next request, `initialize_checkout` does one of the following:

| Situation | Result |
|---|---|
| The user already has a checkout, and the session holds a saved anonymous checkout | `merge_checkouts` copies the anonymous cart's requestables into the user's checkout, skipping preparations the user already has. It then deletes the anonymous checkout. The user's checkout becomes `@checkout`. |
| The user already has a checkout, and there is nothing to merge | The user's checkout becomes `@checkout`. |
| The user has no checkout | The current checkout (saved or not) is assigned to the user and saved. The anonymous cart simply becomes the user's cart. |

Notes on merging:

- Only requestables with a preparation are copied, and `saved_for_later` is kept. `Unavailable` and `NoLongerAvailable` rows are **not** copied (see [Known gaps](#10-known-gaps)).
- Copying uses `insert_all`, so it skips callbacks and doesn't touch the user's checkout. The user's checkout is never purged, so this is harmless.

### Signing out

Devise resets the session. The user's checkout stays attached to their account and comes back on the next sign-in. The now-anonymous browser starts again with an unsaved cart.

---

## 3. Adding items

**Where:** the preparation buttons on item pages and collection item cards ([`collections/_preparation_for_checkout.html.erb`](../app/views/collections/_preparation_for_checkout.html.erb)).

- Every preparation with `count > 0` gets a button. If the preparation is not in the cart, the button posts to `checkout/add`. If it is in the cart (the check is `preparation_in_checkout?`), the button is green and posts to `checkout/remove_preparation`, so it works as a toggle.
- Preparations with `count == 0` are shown as disabled buttons under "Temporarily unavailable".

**`CheckoutController#add`** ([`checkout_controller.rb`](../app/controllers/checkout_controller.rb)):

1. Finds the preparation.
2. Calls `persist_checkout!`, which saves an anonymous checkout the first time and stores its id in the session.
3. Creates a `Requestable` with `count: 1`, `item_id`, and a text snapshot (`preparation_type`, `item_name`, `collection` = the collection's division).
4. Re-renders the cart, the navbar totals, the flash, and the item card or row the button came from, using Turbo Streams.

Adding is allowed without signing in. Sending a request is not (sections 6 and 7).

---

## 4. Changing and removing items

All of these are `POST` actions in `CheckoutController`, called from the checkout page ([`checkout/_checkout.html.erb`](../app/views/checkout/_checkout.html.erb), [`checkout/_saved_list.html.erb`](../app/views/checkout/_saved_list.html.erb)) and answered with Turbo Streams. Each action only looks at rows in the **current visitor's** `@checkout`, so ids from another cart are ignored.

| Action | Triggered by | What it does |
|---|---|---|
| `change` | The count dropdown (offers 0 up to the preparation's current stock; submits on change) | Count > 0: updates `requestable.count`. Count 0: destroys the requestable. |
| `remove` | "Remove" on a cart or saved row (asks for confirmation) | Destroys the requestable by id. |
| `remove_preparation` | The green toggle button on item pages | Destroys the requestable for that preparation. |
| `save_for_later` | "Save for Later" | Sets `saved_for_later = true`. The row leaves both cart lists and both request flows. |
| `move_back` | "Move to Checkout" in Saved for Later | Sets `saved_for_later = false`. |
| `remove_unavailable` | "Remove" in Temporarily Unavailable | Destroys the `Unavailable` row. |
| `remove_no_longer_available` | "Remove" in No Longer Available | Destroys the `NoLongerAvailable` row. |

`remove`, `remove_unavailable` and `remove_no_longer_available` also call `authorize @checkout` for signed-in users ([`checkout_policy.rb`](../app/policies/checkout_policy.rb)).

### One cart row, two lists

The checkout page shows requestables in two sections, but both come from the same rows:

- **Loan Request:** items from collections that accept loans (`@loan_available`).
- **Information Request:** every item in the cart (`@all_requestables`), including items from collections that only accept information requests.

Removing an item in either section removes the same requestable, which is why the confirmation says it "will be removed from both Information Requests and Loan Requests".

---

## 5. Unavailable and no-longer-available items

### How an item becomes unavailable

Stock and catalog data change outside the cart:

| Cause | Effect on the database | Effect on cart rows |
|---|---|---|
| A loan request is sent and reduces stock ([section 7](#7-loan-requests)) | `preparations.count` goes down, possibly to 0 | None until the next availability check |
| Item import sets a preparation's count to 0 | `preparations.count = 0` | None until the next availability check |
| Item import runs for an item at all (see [Known gaps](#10-known-gaps)) | All its preparations are deleted and recreated with new ids | `requestables.preparation_id` becomes `NULL` straight away |
| Item import removes an item (not in the file, or no preparations) | Item, preparations and identifications are deleted | `requestables.item_id` and `preparation_id` become `NULL`; the item's `unavailables` rows are deleted |

When `preparation_id` or `item_id` is `NULL`, the row drops out of `active_in_checkout` immediately. It disappears from the cart lists and the navbar count even before the availability check converts it.

### The availability check

`checkout_availability` in [`application_controller.rb`](../app/controllers/application_controller.rb) runs:

- every time the checkout page is opened (`CheckoutController#show`), and
- on loan request step five, the review page (`LoanRequestsController#step_five`).

It never runs on other pages or when a request is sent.

For each requestable in the cart, including saved-for-later rows:

| Item | Preparation | Result |
|---|---|---|
| exists | exists, `count == 0` | Create `Unavailable(item, preparation_type)`, destroy the requestable, mention it in the alert |
| exists | exists, `count` < requested | Lower `requestable.count` to the available stock (no alert) |
| exists | exists, enough stock | No change |
| exists | missing (`NULL`) | Create `Unavailable(item, preparation_type)`, destroy the requestable, mention it in the alert |
| missing | — | Create `NoLongerAvailable` from the text snapshot, destroy the requestable, mention it in the alert |

Then, for each `Unavailable` row: if the item now has a preparation of that type with `count > 0` **and** that preparation is already back in the cart as a requestable, the `Unavailable` row is destroyed. The check does **not** put items back in the cart automatically. The visitor has to open the item page and add the preparation again. That page link is shown on the Unavailable row.

If anything was converted, the page shows the alert "*<types>* preparation(s) are no longer available and have been removed from Checkout."

### What the visitor sees

- **Temporarily Unavailable:** collection, an item link (to check when stock is back), the preparation type, and a Remove button.
- **No Longer Available:** the stored collection, item name and preparation type (no link, because the item is gone), and a Remove button.

Neither kind of row is included in information or loan requests.

---

## 6. Information requests

**Flow:** checkout page → "Send Information Request" (signed-in users only; anonymous visitors see "Sign In to Send Information Request") → [`InformationRequestsController`](../app/controllers/information_requests_controller.rb) `new` → `send_information_request`.

1. The form lists every `active_in_checkout` requestable as text (`get_checkout_items` in [`application_helper.rb`](../app/helpers/application_helper.rb)). The user ticks the items to ask about, chooses who to send it to, and writes a question.
2. On submit, only ticked items that are still in the cart are kept, so a tampered form can't add arbitrary text.
3. An `InformationRequest` is saved with a **text snapshot** of the items (`checkout_items` string array) and the matching `collection_ids`.
4. Two emails are sent: the request itself and a confirmation to the user.

**Effect on the checkout: none.** No row is changed, stock is not reduced, and the items stay in the cart. The page says so: "Your checkout will not be affected — items will still be here when you return."

The availability check does not run in this flow.

---

## 7. Loan requests

**Flow:** checkout page → "Send Loan Request" (shown only when the cart has at least one loanable item, and only for signed-in users) → [`LoanRequestsController`](../app/controllers/loan_requests_controller.rb):

| Step | Action | Checks |
|---|---|---|
| 1 | `new` | Shows the user information (name, affiliation, …) |
| 2 | `step_two` | First name, last name and affiliation must be filled in; shows the general loan questions |
| 3 | `step_three` | All required loan questions answered; shows the questions of each collection in the cart |
| 4 | `step_four` | All required collection questions answered; choose a shipping address |
| 5 | `step_five` | An address was chosen. **Runs the availability check**, then shows the items to be sent. |
| — | `send_loan_request` | The cart has at least one `active` requestable |

Only `active` requestables take part: not saved for later, with a preparation and an item, from a collection that accepts loan requests.

### What `send_loan_request` does

1. Collects the items (`get_loan_checkout_items`) and the collection ids, and looks up each collection's request email. If no collection has one, it falls back to the default address.
2. Saves a `LoanRequest` with a **text snapshot** of the items, the collection ids, the recipients, and copies of the user's answer attachments.
3. Generates and attaches a PDF and a CSV of the request.
4. Emails the collections, and sends the user a confirmation.
5. Cleans up the checkout (`clean_up_checkout_items`) in one transaction:
   - Locks the preparations involved and lowers each `preparations.count` by the requested amount (never below 0).
   - Deletes the cart's `active` requestables.
6. Redirects to the checkout page with "Loan request sent. Check your Profile for details."

### What stays in the cart afterwards

| Stays | Why |
|---|---|
| Saved-for-later rows | Not `active` |
| Items from collections that only accept information requests | Not `active`; still usable for information requests |
| Temporarily Unavailable and No Longer Available rows | Not requestables |

### Effect on other carts

The lower `preparations.count` affects everyone. Other carts that hold the same preparation are adjusted on their owners' next availability check. Their count is lowered, or the row moves to "Temporarily Unavailable" if the stock reached 0. On item pages, the preparation's button becomes disabled once its count is 0.

---

## 8. Cleaning up anonymous carts

Anonymous carts can't be reached once the browser session ends, so they are deleted by [`AnonymousCheckoutPurger`](../app/services/anonymous_checkout_purger.rb), run by `rake checkouts:purge_anonymous` ([`lib/tasks/checkouts.rake`](../lib/tasks/checkouts.rake)). It is meant to be scheduled daily, for example as a Hatchbox cron job.

| Cart | Deleted after |
|---|---|
| Anonymous, with no entries of any kind | 1 day without activity (`EMPTY_AFTER`) |
| Anonymous, with entries | 30 days without activity (`ABANDONED_AFTER`) |
| Belongs to a user | Never |

"Activity" means the **latest change to the cart**, not its age. It is the newest of `checkouts.updated_at` and the `updated_at` of each requestable, unavailable and no-longer-available row. Because entries touch their checkout, `checkouts.updated_at` normally covers this on its own. The entry timestamps are a fallback for carts edited before touching was added. A visitor who keeps one browser session open for weeks and adds something today keeps the cart.

Deleting happens in batches of 5,000, one transaction per batch:

1. Lock the candidate checkout rows (`FOR UPDATE OF checkouts SKIP LOCKED`). A cart that a request is changing at that moment is skipped and picked up on a later run.
2. Re-check eligibility for the locked rows, so a change committed just before the lock still saves the cart.
3. Delete the entries, then the checkouts, with `delete_all`.

While a checkout is locked, a sign-in can't take it over, entries can't be added, changed or removed, and nothing can touch it. Those requests wait until the batch commits.

A request can still load a cart (in `initialize_checkout`) just before the purger deletes it. `@checkout` then still reports `persisted?`, but the row is gone. When an entry is about to be added, its checkout lock finds no row and raises `Checkout::Gone` before the `INSERT`, so the request never hits a foreign key error:

- **Adding an item** (`checkout/add`) runs inside `with_persisted_checkout`, which starts a new cart and adds the item to it. The visitor sees the add succeed.
- **Any other cart write** (for example the availability check on the checkout page) is caught by `rescue_from Checkout::Gone`. The visitor gets a new, empty cart: a `GET` is redirected to the same page, and other requests go to the checkout page with "Your cart had expired. Please try again."

Updating or removing an entry of a deleted cart needs no handling, because the purger deleted the entry too and the statement changes nothing.

---

## 9. Rules for code that changes a cart

Follow these when writing new code that adds, changes or deletes cart entries.

1. **Use normal Active Record calls** (`create`, `update`, `destroy`). The [`CheckoutEntry`](../app/models/concerns/checkout_entry.rb) concern then does two things:
   - it touches the checkout, recording activity, and
   - it locks the checkout row before the entry's own SQL.
2. **Lock order is checkout first, then entries.** The purger uses this order. Doing it the other way around (entry first, then checkout) can deadlock with the purger, and PostgreSQL will abort one side.
3. **Bulk writes** (`delete_all`, `update_all`, `insert_all`, `update_column`) skip callbacks, so they neither touch nor lock. If they change entries of a cart that might be anonymous, first call `Checkout.lock_for_entry_changes(checkout_ids)` inside the same transaction. `merge_checkouts` shows the pattern. Bulk writes on a signed-in user's cart don't need this, because the purger never locks those carts.
4. **Add to the cart inside `with_persisted_checkout { ... }`**. It saves an anonymous visitor's `@checkout` if needed (`persist_checkout!`) and recovers from `Checkout::Gone` by starting a new cart and running the block again.
5. **Never trust ids from the form.** Look entries up through `@checkout.requestables` (or `unavailables`, `no_longer_availables`).

The concurrency guarantees are tested in [`anonymous_checkout_purger_concurrency_spec.rb`](../spec/services/anonymous_checkout_purger_concurrency_spec.rb).

---

## 10. Known gaps

These are current behaviours, found while writing this document, that may be worth fixing.

| # | Gap | Effect |
|---|---|---|
| 1 | **Every item import replaces all preparations of each imported item** (`ItemImportService#update_preparations` deletes and recreates them). | Every cart row for those items loses its `preparation_id`. The rows vanish from the cart at once, and on the next checkout visit they become "Temporarily Unavailable", even when the preparation is still in stock. The visitor has to add them again. |
| 2 | `merge_checkouts` deletes the anonymous cart's requestables but not its `unavailables` or `no_longer_availables`. | If those exist, deleting the anonymous checkout fails on the foreign key. The error is logged and swallowed, and the anonymous cart stays until the purger removes it. Those rows are not copied to the user's cart either. |
| 3 | `add` doesn't check for an existing requestable for the same preparation, or that the preparation is in stock. | Double submits, such as two tabs, can create duplicate rows. Adding an out-of-stock preparation by a direct POST works and is only caught by the next availability check. |
| 4 | `change` doesn't cap `count` at the preparation's stock on the server. | The dropdown limits it, and the next availability check lowers it. A direct POST can store a larger count until then. |
| 5 | `send_loan_request` doesn't re-run the availability check after step five. | If stock changes between step five and sending, the request goes out with the old counts. The stock decrement is clamped at 0. |
| 6 | `User has_one :checkout, dependent: :destroy`, but `Checkout` has no `dependent:` on its entries. | Destroying a user whose cart has entries fails on the foreign key. |
| 7 | `requestables.loan_request` is unused. | Dead column. |

---

## 11. Code map

| Concern | File |
|---|---|
| Checkout lookup, lazy creation, sign-in merge, availability check | [`app/controllers/application_controller.rb`](../app/controllers/application_controller.rb) |
| Cart actions (add, change, remove, save for later, …) | [`app/controllers/checkout_controller.rb`](../app/controllers/checkout_controller.rb) |
| Information requests | [`app/controllers/information_requests_controller.rb`](../app/controllers/information_requests_controller.rb) |
| Loan request steps, sending, stock decrement | [`app/controllers/loan_requests_controller.rb`](../app/controllers/loan_requests_controller.rb) |
| Cart item text for requests | [`app/helpers/application_helper.rb`](../app/helpers/application_helper.rb) (`get_checkout_items`, `get_loan_checkout_items`, …) |
| Models | [`checkout.rb`](../app/models/checkout.rb), [`requestable.rb`](../app/models/requestable.rb), [`unavailable.rb`](../app/models/unavailable.rb), [`no_longer_available.rb`](../app/models/no_longer_available.rb), [`concerns/checkout_entry.rb`](../app/models/concerns/checkout_entry.rb) |
| Authorization | [`app/policies/checkout_policy.rb`](../app/policies/checkout_policy.rb) |
| Checkout page | [`app/views/checkout/`](../app/views/checkout/) |
| Add/remove buttons on item pages | [`app/views/collections/_preparation_for_checkout.html.erb`](../app/views/collections/_preparation_for_checkout.html.erb) |
| Anonymous cart cleanup | [`app/services/anonymous_checkout_purger.rb`](../app/services/anonymous_checkout_purger.rb), [`lib/tasks/checkouts.rake`](../lib/tasks/checkouts.rake) |
| Import (changes stock and deletes preparations and items) | [`app/services/item_import_service.rb`](../app/services/item_import_service.rb) |
