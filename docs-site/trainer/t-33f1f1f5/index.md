---
search:
  exclude: true
robots: noindex, nofollow
---

# Bug mode: trainer's answer key

!!! warning "For trainers only"
    This page exists only in the wiki of a local bug-mode stack. It is not linked from the wiki
    and not in its search. Do not share the URL with students. The design is in the
    [bug mode plan](../reference/BUG_MODE_PLAN.md). Line numbers refer to the code read on
    2026-12-03 and will move; the function names are the stable reference. The symptoms were
    derived from reading the code; each one is confirmed in the release walkthrough.

Start the stack with bugs:

```bash
docker compose -f lightweight-docker-compose.yml -f docker-compose.bugs.yml up -d
```

The header shows "Training mode" and every service logs
`Bug mode is ON: planted defects are active (training only)`.

**Legend.** *Where*: repository and injection point. Repository
names are short: `backend` = backend-rs, `frontend` = vite-react-frontend, `warehouse`,
`payment`, `notification`, `delivery`, `llm` = the `*-service-rs` repositories.

## Overview

| ID | Component | Technique | One-line symptom |
|----|-----------|-----------|------------------|
| B01 | backend | boundary | exactly 1000 loyalty points is still BRONZE |
| B02 | backend | boundary | stock equal to the threshold shows "In stock" |
| B03 | backend | boundary | max price filter excludes a product at exactly the max |
| B04 | backend | pagination | search page 2 starts one product late |
| B05 | backend | rounding | percentage coupon rounds the discount down |
| B06 | backend | time | coupon expires one hour early |
| B07 | backend | state | DELIVERED order can go back to SHIPPED |
| B08 | backend | consistency | adding a product already in the cart replaces its quantity |
| B09 | backend | equivalence | cart badge counts products, not units |
| B10 | backend | authorization | a customer can open another customer's order |
| B11 | backend | filtering | "PENDING" order filter also shows cancelled orders |
| B12 | backend | equivalence | lower-case gift card code is rejected |
| B13 | backend | consistency | order VAT differs from the checkout preview |
| B14 | backend | sorting | wishlist shows the newest item last |
| B15 | backend | state | password reset link works twice |
| B16 | backend | boundary | four-letter first name rejected at sign-up |
| B17 | frontend | boundary | cart "+" allows stock + 1 |
| B18 | frontend | error handling | failed quantity update keeps the rejected value |
| B19 | frontend | time zone | expired reservation not reported east of UTC |
| B20 | frontend | rounding | non-USD prices one cent too low |
| B21 | frontend | equivalence | ZIP+4 postcode rejected at checkout |
| B22 | frontend | formatting | "Pay $1029.9" button |
| B23 | frontend | pagination | "Showing 1–12 of 5" |
| B24 | frontend | pagination | admin order filter keeps the old page |
| B25 | frontend | error handling | unknown VAT country reported as an outage |
| B26 | frontend | consistency | product card not refreshed after "Add to cart" |
| B27 | frontend | authorization | customer can open admin pages (data still refused) |
| B28 | warehouse | boundary | buying exactly the remaining stock fails |
| B29 | warehouse | consistency | cancelling restores one unit per product |
| B30 | warehouse | consistency | the same item can be returned twice |
| B31 | warehouse | equivalence | damaged returns go back into stock |
| B32 | warehouse | rounding | return refund ignores the coupon |
| B33 | warehouse | boundary | receiving exactly the outstanding PO quantity fails |
| B34 | warehouse | time | PO expected date uses hours instead of days |
| B35 | payment | boundary | card expiring this month is "expired" |
| B36 | payment | boundary | four-digit CVC rejected |
| B37 | payment | equivalence | insufficient-funds test card succeeds |
| B38 | payment | state | any 3-D Secure code is accepted |
| B39 | payment | state | full refund stays "Partially refunded" |
| B40 | payment | rounding | partial refund drops the cents |
| B41 | notification | state | re-enabled webhook keeps its failures |
| B42 | notification | equivalence | webhook gets events it did not subscribe to |
| B43 | notification | consistency | shipping email swaps carrier and tracking number |
| B44 | notification | sorting | My notifications oldest first |
| B45 | delivery | boundary | courier makes one attempt too many |
| B46 | delivery | state | parcel skips "In transit" |
| B47 | delivery | state | paused courier keeps moving |
| B48 | delivery | consistency | tracking shows the country as the city |
| B49 | delivery | time zone | tracking times labelled UTC are local |
| B50 | llm | equivalence | "in stock" tool lists out-of-stock products |
| B51 | llm | boundary | product tool returns one product fewer than asked |
| B52 | llm | consistency | product snapshot describes the wrong product |

**Bugs that meet.** Some bugs touch the same flow; when students report one, the other can
change what they see:

- B17 and B18 (cart row): raising the quantity to stock + 1 triggers the error that B18
  mishandles. Teach them together.
- B32 and B40 (refunds): the return screen shows the uncouponed amount (B32), the payment shows
  that amount without cents (B40). Use an order without a coupon to isolate B40.
- B08 and B26: after B26 the card still says "Add to cart"; clicking again replaces the
  quantity (B08) instead of adding.
- B28 and B17: B28 is about checkout with exactly the stock; B17 about the cart going above it.

## Backend (backend-rs)

### B01 · Loyalty tier boundary
- **Where:** `src/cart/loyalty.rs` `tier_for`. Planted: `>= 1_000` behaves as `> 1_000`.
- **Repro:** admin creates a product at $1000.00; a customer buys one (1 point per full unit
  of the total); open *Loyalty*.
- **Expected:** SILVER at 1000 points. **Bug:** BRONZE until 1001.

### B02 · Low-stock boundary
- **Where:** `src/catalog/inventory.rs` `classify`. Planted: `quantity <= threshold` → `<`.
- **Repro:** Admin → Inventory, set a product's stock equal to the threshold.
- **Expected:** "Low stock". **Bug:** "In stock".

### B03 · Maximum price filter
- **Where:** `src/catalog/search.rs` `filters`. Planted: `p.price <= max` → `<`.
- **Repro:** Products → set *Max price* to a product's exact price.
- **Expected:** the product is listed (the minimum is inclusive too). **Bug:** missing; the
  same value as *Min price* works, which makes a good asymmetry exercise.

### B04 · Search pagination
- **Where:** `src/catalog/search.rs` `run`. Planted: `offset = page * size + 1` for pages after
  the first.
- **Repro:** search results over two pages; compare page 1 + page 2 with the full list
  (or `GET /api/v1/products/search?size=2&page=0`, then `page=1`).
- **Expected:** contiguous pages. **Bug:** every page after the first starts one product
  late, so the first product of page 2 is never shown (later pages only shift).

### B05 · Percentage coupon rounding
- **Where:** `src/cart/coupons.rs` `discount`. Planted: round down to cents instead of half-up.
- **Repro:** admin creates a 15% coupon; cart subtotal $33.33 (3 × $11.11); apply.
- **Expected:** $5.00 off (4.9995 half-up). **Bug:** $4.99.

### B06 · Coupon expiry one hour early
- **Where:** `src/cart/coupons.rs` `evaluate`. Planted: compares `valid_until` with `now + 1h`.
- **Repro:** admin creates a coupon valid until about 30 minutes from now; apply it.
- **Expected:** accepted. **Bug:** "Coupon has expired".

### B07 · Backwards order status
- **Where:** `src/orders/lifecycle.rs` `can_move`. Planted: `DELIVERED → SHIPPED` allowed.
- **Repro:** Admin → Orders, a DELIVERED order → status SHIPPED.
- **Expected:** refused (DELIVERED is terminal). **Bug:** accepted; other backwards moves are
  still refused.

### B08 · Add to cart replaces the quantity
- **Where:** `src/cart/mod.rs` `add_item` (`new_quantity`). Planted: use the added quantity
  instead of `current + quantity` when the line exists.
- **Repro:** add 2 of a product, then add 1 more.
- **Expected:** 3. **Bug:** 1.

### B09 · Cart badge counts lines
- **Where:** `src/cart/mod.rs` `summary` (`total_items`). Planted: +1 per line instead of
  `item.quantity`.
- **Repro:** product A × 3 and product B × 1 in the cart.
- **Expected:** badge 4. **Bug:** 2.

### B10 · Another customer's order
- **Where:** `src/orders/mod.rs` `get_order`. Planted: the ownership filter is skipped.
- **Repro:** customer A places order N; customer B opens `/orders/N`
  (or `GET /api/v1/orders/N`).
- **Expected:** 404 "Order not found". **Bug:** A's order, address included.

### B11 · Order status filter
- **Where:** `src/orders/mod.rs` `user_orders`. Planted: `status = $2` also matches
  `CANCELLED` (count and page use the same filter).
- **Repro:** one PENDING and one cancelled order; My Orders → filter PENDING.
- **Expected:** only PENDING. **Bug:** both.

### B12 · Gift card code case
- **Where:** `src/cart/gift_cards.rs` `well_formed`. Planted: no `.to_uppercase()`.
- **Repro:** admin issues a card; check its balance (or apply it) typing the code in lower case.
- **Expected:** found. **Bug:** "Gift card code must look like GC-XXXX-XXXX-XXXX".

### B13 · Order VAT versus preview
- **Where:** `src/orders/checkout.rs` `contribute_vat`. Planted: VAT computed on top of the
  total (`total × rate / 100`) instead of contained in it.
- **Repro:** cart worth $100.00, checkout with country PL; note the preview; place the order.
- **Expected:** order shows the preview's VAT 18.70 / net 81.30. **Bug:** 23.00 / 77.00. The
  charged amount is unchanged.

### B14 · Wishlist order
- **Where:** `src/catalog/wishlist.rs` `list`. Planted: `ORDER BY … ASC`.
- **Repro:** add A, then B, then C to the wishlist.
- **Expected:** C, B, A. **Bug:** A, B, C.

### B15 · Reusable reset link
- **Where:** `src/password_reset.rs` `reset`. Planted: the used token is not deleted.
- **Repro:** Forgot password → open the link from the local mail catcher → set password X →
  open the same link again → set password Y.
- **Expected:** "Invalid password reset token". **Bug:** accepted; Y now works.

### B16 · Sign-up name length
- **Where:** `src/users/dto.rs` `Register::bind`. Planted: `size_min(5, …)` for first and last
  name with the message still saying 4 (profile edit is unchanged).
- **Repro:** register with first name "Anna".
- **Expected:** accepted. **Bug:** "Minimum firstName length: 4 characters", which contradicts
  the input; the client check (minimum 4) let it through.

## Frontend (vite-react-frontend)

### B17 · Cart quantity limit
- **Where:** `src/components/cart/CartItem.tsx` `maxQuantity`. Planted: `stock + 1`.
- **Repro:** product with stock N in the cart; press "+" to the limit.
- **Expected:** "+" disabled at N. **Bug:** N + 1 is reachable; saving it fails.

### B18 · Failed update not reverted
- **Where:** `src/components/cart/CartItem.tsx` update error path. Planted: the reset to the
  saved quantity is skipped.
- **Repro:** trigger B17 (or lower the stock as admin) and save the quantity.
- **Expected:** error toast and the row back at the saved quantity. **Bug:** the row keeps the
  rejected value and disagrees with the summary until reload.

### B19 · Reservation expiry time zone
- **Where:** `src/lib/reservation.ts` `parseInstant`. Planted: the `Z` suffix is not added, so a
  UTC timestamp without an offset is read as browser-local time. `reservationExpiresAt` carries
  `Z` and is unaffected; the order's `updatedAt` (the cancellation time) has no offset.
- **Repro:** browser on Europe/Warsaw; place an order and let its reservation expire (or expire
  it with the admin time control); open the cancelled order.
- **Expected:** "Reservation expired. The order was not paid in time…". **Bug:** the note is
  missing east of UTC (the cancellation looks earlier than the deadline); correct in a UTC
  browser. Switch the OS time zone to show the difference.

### B20 · Display currency rounding
- **Where:** `src/lib/money.ts` `convertFromUsd`. Planted: `Math.floor` instead of half-up.
- **Repro:** choose EUR or PLN; compare prices with `GET /api/v1/currencies/convert`.
- **Expected:** same as the API. **Bug:** some prices one cent lower; USD is unaffected.

### B21 · ZIP+4 postcode
- **Where:** `src/lib/commerceValidation.ts` `zipCode`. Planted: the ZIP+4 form is left out of
  the pattern.
- **Repro:** checkout with ZIP `12345-6789`.
- **Expected:** accepted (as are `12`, `12-345`, `12345`). **Bug:** "Invalid postal/zip code format".

### B22 · Pay button format
- **Where:** `src/components/payments/CardPaymentForm.tsx`, button label. Planted:
  `` `Pay $${amountDue}` `` instead of `formatPrice`.
- **Repro:** an order whose total ends in 0 cents or exceeds $1,000; open the payment page.
- **Expected:** "Pay $1,029.90". **Bug:** "Pay $1029.9", while the total elsewhere is formatted.

### B23 · Result counter
- **Where:** `src/components/products/ProductSearch.tsx` `lastShown`. Planted: no `Math.min`
  with the total.
- **Repro:** a search with fewer results than a page.
- **Expected:** "Showing 1–5 of 5". **Bug:** "Showing 1–12 of 5".

### B24 · Admin order filter page
- **Where:** `src/components/admin/AdminOrderList.tsx` `handleStatusChange`. Planted: the page
  is not reset to the first.
- **Repro:** Manage Orders with more than 20 orders → page 3 → filter "Cancelled".
- **Expected:** page 1 of the cancelled orders. **Bug:** "Page 3 of 1" and "No orders found".

### B25 · VAT preview message
- **Where:** `src/components/checkout/CheckoutTaxPreview.tsx`. Planted: a 404 is treated like
  any other error.
- **Repro:** checkout with country "Atlantis".
- **Expected:** "No VAT rate for "Atlantis"; the order is placed without VAT." **Bug:** "VAT
  preview is unavailable right now."

### B26 · Product card not refreshed
- **Where:** `src/components/products/ProductCard.tsx` `handleAddToCart`. Planted: the cart
  query is not invalidated.
- **Repro:** Products → "Add to Cart" on a product.
- **Expected:** "1 in cart", "Update Cart" and the header count update at once. **Bug:** only the
  toast; everything is right after a reload.

### B27 · Client-side role guard
- **Where:** `src/components/ProtectedRoute.tsx`. Planted: the role check is skipped.
- **Repro:** sign in as a customer; open `/admin/orders`.
- **Expected:** redirect to `/`. **Bug:** the admin page opens and shows "Error loading orders"
  (the backend still refuses the data). Good for discussing client versus server checks.

## Warehouse (warehouse-service-rs)

### B28 · Last unit cannot be bought
- **Where:** `src/stock/service.rs` `reserve`. Planted: `quantity < requested` → `<=`.
- **Repro:** admin sets stock to 3; a customer checks out 3 of it. Then try 2.
- **Expected:** 3 can be bought; stock goes to 0. **Bug:** "Insufficient stock" for 3; 2 works.

### B29 · Stock restore on cancellation
- **Where:** `src/stock/jobs.rs` `restore` and `src/stock/service.rs` `put_back` (one bug, two
  points, so both cancellation paths behave the same). Planted: `delta: 1`.
- **Repro:** note stock 20; order 3; cancel the order; wait a few seconds; check Inventory.
- **Expected:** 20. **Bug:** 18; the movement history shows `+1`.

### B30 · Returning the same item twice
- **Where:** `src/returns.rs` `create`. Planted: already returned quantities are ignored.
- **Repro:** a delivered order with 1 unit; create a return; create a second return for the
  same product.
- **Expected:** 409 "exceeds the returnable quantity of 0". **Bug:** accepted.

### B31 · Damaged items restocked
- **Where:** `src/returns.rs` `receive`. Planted: any condition counts as resellable.
- **Repro:** approve a return; record its receipt as DAMAGED; check Inventory.
- **Expected:** stock unchanged. **Bug:** stock up with a `RETURN_RESTOCKED` movement.

### B32 · Refund ignores the coupon
- **Where:** `src/returns.rs` `proportional_refund`. Planted: the item value is refunded without
  the order's discount ratio.
- **Repro:** order 2 items with a 10% coupon; deliver; return 1 item (partial return only, a
  full return asks for more than was paid).
- **Expected:** 90% of the item price. **Bug:** 100% in "Estimated refund" and "Refunded".

### B33 · Purchase order receipt boundary
- **Where:** `src/purchasing.rs` `receive`. Planted: `quantity > outstanding` → `>=`.
- **Repro:** submit a PO for 10 units; book a receipt of 10.
- **Expected:** stock +10, PO RECEIVED. **Bug:** "exceeds the outstanding quantity of 10"; the
  PO can never be completed.

### B34 · Purchase order expected date
- **Where:** `src/purchasing.rs` `submit`. Planted: lead time added as hours.
- **Repro:** submit a PO for a supplier with a 7-day lead time.
- **Expected:** expected in 7 days. **Bug:** expected in 7 hours.

## Payment (payment-service-rs)

### B35 · Card expiring this month
- **Where:** `src/card.rs` `is_expired`. Planted: `<` → `<=` on (year, month).
- **Repro:** pay with 4242 4242 4242 4242, expiry = the current month and year.
- **Expected:** captured (valid to the end of the month). **Bug:** the form accepts it, then the
  server says "Card has expired".

### B36 · Four-digit CVC
- **Where:** `src/request.rs` `cvc_shape`. Planted: `3..=4` → `3..=3`.
- **Repro:** pay with Amex 3782 822463 10005, CVC 1234.
- **Expected:** captured. **Bug:** "CVC must be 3 or 4 digits", contradicting the input.

### B37 · Insufficient-funds test card
- **Where:** `src/card.rs` `behaviour`. Planted: 4000 0000 0000 9995 captures.
- **Repro:** pay with 4000 0000 0000 9995.
- **Expected:** failed, "Your card has insufficient funds", order still PENDING. **Bug:** PAID.

### B38 · 3-D Secure code
- **Where:** `src/card.rs` `three_ds_approved`. Planted: any six characters pass.
- **Repro:** pay with 4000 0000 0000 3220; enter 000000 in the challenge.
- **Expected:** failed (THREE_DS_FAILED), order still payable. **Bug:** captured.

### B39 · Full refund state
- **Where:** `src/model/state_machine.rs` `refund`. Planted: always `PartiallyRefunded`.
- **Repro:** pay an order; cancel it (full refund); wait about 5 s; open its payment.
- **Expected:** "Refunded". **Bug:** "Partially refunded" with the full amount refunded.

### B40 · Partial refund cents
- **Where:** `src/refunds.rs` `refund`. Planted: a partial refund (less than what is still
  refundable) is floored to whole units; a full refund is not, so B39 stays visible.
- **Repro:** pay an order without a coupon; deliver; return one item priced with cents
  (e.g. $12.99); wait about 5 s.
- **Expected:** $12.99 refunded. **Bug:** $12.00.

## Notification (notification-service-rs)

### B41 · Re-enabled webhook
- **Where:** `src/webhooks/service.rs` `update`. Planted: re-enabling keeps the failure counter
  and the disabled reason.
- **Repro:** a webhook to a failing target; Test it 2–3 times; disable; enable.
- **Expected:** active, 0 failures, no reason. **Bug:** "Active" next to the failures and a red
  "Disabled: …" banner.

### B42 · Event type matching
- **Where:** `src/webhooks/delivery_log.rs` `record_event`. Planted: matches on the prefix before
  the dot.
- **Repro:** webhook to an inbox subscribed only to `order.paid`; place an order and cancel it.
- **Expected:** nothing delivered. **Bug:** `order.created` and `order.cancelled` arrive.

### B43 · Shipping email
- **Where:** `src/emails/renderer.rs` `render` (shipped). Planted: carrier and tracking number
  swapped.
- **Repro:** pay an order and have it shipped; open My notifications.
- **Expected:** "on its way with DHL. Tracking number: 1Z…". **Bug:** the two swapped.

### B44 · Email list order
- **Where:** `src/emails/mod.rs` `list`. Planted: `ORDER BY created_at ASC`.
- **Repro:** generate two or more emails; open My notifications.
- **Expected:** newest first. **Bug:** oldest first; new emails land on the last page.

## Delivery (delivery-service-rs)

### B45 · One attempt too many
- **Where:** `src/domain.rs` `courier_step`. Planted: `attempts < max_attempts` → `<=`.
  (`APP_BUG_MODE` must be `true`/`false` for this service; the overlay sets `true`.)
- **Repro:** ship an order; tracking page → "Next attempt fails" → "Advance" until attempt 2
  failed → "Advance" once more.
- **Expected:** RETURNING after 2 of 2. **Bug:** "Out for delivery again (attempt 3 of 2)".

### B46 · Skipped "In transit"
- **Where:** `src/domain.rs` `courier_step`, PACKED branch. Planted: goes straight to
  OUT_FOR_DELIVERY.
- **Repro:** ship an order; tracking page → "Advance" once.
- **Expected:** IN_TRANSIT ("Central sorting hub"). **Bug:** "Out for delivery"; the timeline has
  no transit entry.

### B47 · Pause ignored
- **Where:** `src/store.rs` `due`. Planted: the `AND NOT paused` condition is dropped.
- **Repro:** a moving delivery → "Pause courier" → wait 30 s → reload.
- **Expected:** no movement while paused. **Bug:** the status keeps changing; the button still
  says "Resume courier".

### B48 · City shows the country
- **Where:** `src/backend.rs` `destination`. Planted: `city` read from the `country` field.
- **Repro:** order with city Kraków; pay; open tracking.
- **Expected:** "To Kraków". **Bug:** "To Poland" (only for deliveries booked in bug mode).

### B49 · Tracking times labelled UTC (micro-frontend)
- **Where:** `mfe/src/api.ts` `formatTime`. Planted: `timeZone: 'UTC'` dropped, suffix kept.
- **Repro:** open tracking; compare an entry with `occurredAt` in the API response (DevTools).
- **Expected:** the API time, in UTC. **Bug:** browser-local time labelled UTC (1 h off in winter
  in Poland).

## LLM (llm-service-rs)

The local stack answers from ollama-mock's fixed scenarios, so these are deterministic.

### B50 · "In stock" ignored
- **Where:** `src/ollama/tools.rs` `list_products`. Planted: the in-stock flag is always false.
- **Repro:** admin sets one smart-home product's stock to 0; tool chat → "Do we have any smart
  home devices in stock?"; read the function output.
- **Expected:** in-stock products only. **Bug:** the product with stock 0 is listed.

### B51 · One product fewer
- **Where:** `src/ollama/tools.rs` `list_products`. Planted: asks the backend for `limit - 1`,
  still reports `size: limit`.
- **Repro:** tool chat → "Walk me through a two-step catalog lookup…"; count the products.
- **Expected:** min(limit, total). **Bug:** `"size": 5` with 4 products.

### B52 · Snapshot of the wrong product
- **Where:** `src/ollama/tools.rs` `product_snapshot`. Planted: looks up `id + 1`.
- **Repro:** tool chat with a product prompt; compare the first listed id with the snapshot id.
- **Expected:** the same product. **Bug:** a different product, or "Product not found".
