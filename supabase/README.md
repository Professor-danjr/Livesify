# Backend plan — GitHub + Vercel + Supabase

The app (`index.html` + `src/elive.js`) is already a static site: it runs
anywhere, including Vercel. Supabase adds the shared backend.

## What maps to what

| App feature today (local) | Supabase version (shared) |
|---|---|
| Guest profile + tokens in `localStorage` | Supabase Auth + `profiles` row |
| Fake/fixed "1 online" + "👁 1" | Realtime `room_presence` (real counts) |
| Rooms hardcoded in JS | `rooms` table (toggle `is_live` remotely) |
| Wallet balance in browser | `wallet_ledger` (append-only, server truth) |
| "I HAVE PAID" records a `pending` order (local) | `topup_orders` row `pending` → you approve → credit |
| Bot chat messages | `room_messages` (+ Realtime) |
| Follows in browser | `follows` table |
| Gift send spends full token cost | **Revenue module**: `gift_transactions` FIFO lots + 50/50 split, `host_ledger`/`developer_ledger` (see `supabase/REVENUE.md`) |
| "I HAVE PAID" creates pending order | Orders list in 📊 Revenue Center → Approve mints FIFO lot + credits wallet |
| App wallet (coins) | `token_lots` (per-top-up FIFO lots) + `profiles.tokens` cache + `wallet_ledger` |
| Host Earnings dashboard | `host_ledger` (earn/reversal/reserve/release/payout) + `v_host_summary` / `v_host_available` |
| Developer Revenue Center | `developer_ledger` (earn/reversal/fee/tax/refund/expense/adjustment) + `v_revenue_daily` |
| Platform audit | `audit_log` (every approval, gift, withdrawal, reversal, config change) |
| Host earnings invisible | 💰 Host Earnings dashboard (Mine): available/pending/lifetime, per-row math, withdrawals |
| No admin tools | 📊 Revenue Center (Mine): totals, reports + CSV, withdrawals, split settings |
| Go Live camera preview only | LiveKit publish + viewer playback via token minter |

## Setup (when you're ready)

1. **Supabase**: new free project → SQL Editor → paste + run `schema.sql`, then `revenue.sql` (50/50 split, FIFO lots, ledgers, withdrawals). Verify with `revenue-tests.sql` (self-contained, rolls back).
2. **Auth**: enable Email (or Phone/OTP) sign-in in Authentication settings.
3. **Keys**: project Settings → API → copy URL + `anon` key into
   `src/backend/supabase-config.js`, set `enabled: true`.
4. **LiveKit** (for Go Live + watching streams):
   - LiveKit Cloud dashboard → copy your API key + **secret** and your
     public WebSocket URL (`wss://…`).
   - Put ONLY the URL in `supabase-config.js` (`livekitUrl`). The key and
     secret go ONLY into Supabase, never into the app or GitHub:
     `supabase secrets set LIVEKIT_API_KEY=APIxxxx LIVEKIT_SECRET=xxxx`
   - Deploy the token minter from the folder containing `supabase/`:
     `supabase functions deploy livekit-token --no-verify-jwt`
     (source: `supabase/functions/livekit-token/index.ts`).
   - The app then mints 2-hour viewer/host tokens server-side; browsers
     never see your secret.
5. **Deploy**: push this folder to GitHub → Vercel import (Framework: Other,
   no build, output `./`). Same files, nothing to change.
6. **Tell me** — I'll wire the app: login screen, ledger balance, realtime
   presence/chat, order submission + your one-click approve.

## Optional later
- Storage bucket `receipts` so users attach payment screenshots to orders.
- Edge Function to auto-credit on your approval click.
- Admin allowlist so only you can approve orders.
