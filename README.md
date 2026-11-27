# Livesify — standalone website (GitHub + Vercel + Supabase-ready)

Prices in Philippine Peso (₱). Fixed rate ₱1 = 1.6 coins, no bonuses:
32/₱20, 80/₱50, 160/₱100, 400/₱250, 800/₱500, 1600/₱1,000 — plus a custom
amount box (min ₱10) at the same rate.
Gifts cost 8–1600 coins; gift revenue splits 50/50 host/developer (see supabase/REVENUE.md).
Not affiliated with ELive.

## Run
Double-click index.html, or: npx serve .

## Deploy (Vercel)
1. GitHub: new repo > upload everything in this folder > Commit
2. Vercel: Add New Project > Import repo > Framework: Other, Build: none, Output: ./ > Deploy

## Top-up (manual QR, PHP)
Methods: MariBank / GCash / Maya (QR + amount + reference shown).
"I HAVE PAID" records a pending order — tokens are credited after you
verify the payment. For real money see supabase/.

## Backend (Supabase, when ready)
1. New Supabase project → SQL Editor → run supabase/schema.sql, then supabase/revenue.sql
   (50/50 revenue sharing, FIFO lots, ledgers, withdrawals — verify with supabase/revenue-tests.sql)
2. Paste URL + anon key into supabase/supabase-config.js, set enabled: true
3. For Go Live: set secrets + deploy supabase/functions/livekit-token
   (see supabase/README.md), add your wss:// LiveKit URL to the config
