# Revenue Sharing Module — 50/50 Host / Developer (configurable)

Financial truth lives in **Postgres** (`revenue.sql`, runs after `schema.sql`).
The app (`src/revenue.js`) mirrors the same math locally until Supabase is wired.

## Coin economy (fixed rate: PHP 1 = 1.6 coins)

- **Conversion is fixed with no bonuses**: `coins = PHP × 1.6` exactly.
  No bonus coins exist, so 1 coin is always exactly ₱0.625 and total gift payouts
  can never exceed cash received. Example: ₱20 → 32 coins → ₱0.625/coin.
- Shop packs: ₱20→32, ₱50→80, ₱100→160, ₱250→400, ₱500→800, ₱1000→1600.
  Plus a custom amount box (whole pesos, min ₱10) at the same rate, floored to whole coins.
- Gift ladder (cost in coins = actual peso value at base rate):
  🍬 8 (₱5), 💝 16 (₱10), 🌹 32 (₱20), ☕ 80 (₱50),
  🎁 160 (₱100), 👑 320 (₱200), 🚀 800 (₱500), 💎 1600 (₱1000).
- Spec headline case, verified end-to-end: a 32-coin gift from a ₱20 lot =
  ₱20.00 gross → **₱10.00 host / ₱10.00 developer**.

## Money rules

- All money = **integer centavos** (PHP×100). Percentages = NUMERIC. No floats.
- Rounding: **round half-up per lot portion**; `host = round(gross × hostPct/100)`,
  `dev = gross − host` (split always sums exactly; ±1c dust per gift is expected —
  e.g. ₱500 spread over 5 gifts lands 25001/24999, never silently lost).
- Per-token value: `paid_centavos ÷ total_tokens` (base + bonus).
- New split settings apply to **future gifts only**; every gift stores its own pcts.

## Tables

| Table | Purpose |
|---|---|
| `revenue_config` (+`revenue_config_audit`) | Active split (initial 50/50), min payout (default ₱500), fee; every change audited |
| `token_lots` | One row per APPROVED top-up: paid ₱, base/bonus/total/remaining, per-token value |
| `gift_transactions` | Financial truth per gift: idempotency key, sender/host, tokens, gross/host/dev, pcts, status |
| `gift_lot_consumption` | FIFO proof: which lots each gift consumed + each portion's ₱ value |
| `host_ledger` / `developer_ledger` | Immutable entries (`earn/reversal/reserve/release/payout`; dev also `fee/tax/refund/expense/adjustment`). Balances are derived, never edited |
| `withdrawals` | `requested → paid/rejected`; reserve on request, release on reject |
| `audit_log` | Every privileged action |

`topup_orders` gained verification columns; `profiles` gained `role`;
old hidden 56/44 prototype columns are dropped by `revenue.sql`.

## Server API (Supabase RPC — single source of truth)

- `fn_approve_topup(order, verified_centavos, base, bonus, admin?) → lot_id` (idempotent per order)
- `fn_send_gift(sender, room, host, gift_id, gift_name, qty, idem_key) → gift_id` (atomic FIFO; `insufficient_balance` / `unknown_gift` on failure, zero writes)
- `fn_request_withdrawal(room, host, gross, method, account, idem_key) → wd_id` (`below_minimum` / `insufficient_earnings`)
- `fn_decide_withdrawal(wd, approve, admin, ref?) → 'paid'/'rejected'` (double-pay blocked)
- `fn_reverse_gift(gift, reason, admin)` (preserves original, offsets both ledgers, restores lots; idempotent)
- `fn_set_revenue_config(host_pct, admin, min?, fee?)` (validates host+dev=100, audits, future-only)

Clients can only SELECT their own rows; all writes go through these functions.

## App wiring (works offline today)

- **Mine → 💰 Host Earnings**: available / pending / lifetime, gifts, tokens, gift value,
  per-row math (`value × pct% = share`), range filters (day/week/month/custom),
  payout request + payout history.
- **Mine → 📊 Revenue Center (admin = device owner until auth lands)**: totals
  (verified top-ups, base/bonus, tokens gifted, revenue, host/dev split, reserved, paid),
  order verification (Approve/Reject → mints lots + credits wallet),
  withdrawal Pay/Reject, split settings, CSV export.
- **Room gifts** send through the FIFO engine with idempotency keys.
- **Wallet → I HAVE PAID** creates a `pending` order; tokens credit only on approval.

## Receipt flow (I HAVE PAID → bottom sheet)

- Tapping **I HAVE PAID** opens a bottom sheet: **📤 Upload receipt**
  (in-app) or **💬 Send via Messenger** (`m.me/anonsoftwares.danilojr`).
- Uploaded images are downscaled (max 1024px JPEG) and attached to the pending
  order. When Supabase is wired, receipts go to the `receipts` storage bucket
  and the path is saved in `topup_orders.proof_url`.
- Either path records a `pending` order. Only the developer approves
  (mints the FIFO lot + credits coins), declines, or deletes it from
  📊 Revenue Center. Approved orders are never deletable (audit).

## Tests

- App: run `Revenue.test()` in the console (or `?test=revenue`) — Tests A–I, isolated stores.
- Database: run `revenue-tests.sql` in the SQL Editor (self-contained, rolls back).

## Wire-up (when Supabase exists)

1. SQL Editor: run `schema.sql`, then `revenue.sql`.
2. Replace the local `Revenue.*` internals with `supabase.rpc('fn_*', …)` calls
   (same names/signatures); keep the dashboards as-is — they already render the same shapes.
3. Set `enabled: true` in `supabase-config.js`.
