-- Livesify Supabase schema (run once in Supabase Dashboard → SQL Editor).
-- Manual-QR top-ups: user submits an order (status 'pending'), YOU verify the
-- real transfer in your bank/e-wallet app, then mark it 'approved' (Dashboard →
-- Table Editor, or a tiny admin page later). Crediting happens ONLY on approval.

-- 1) Profiles (one row per auth user; tokens = cached balance, ledger is truth)
create table if not exists profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text,
  level int not null default 1,
  tokens int not null default 0,
  tickets int not null default 2,
  created_at timestamptz not null default now()
);

-- 2) Rooms (seed your live rooms here; flip is_live to take one offline)
create table if not exists rooms (
  id text primary key,
  host_name text not null,
  country text not null default '',
  tag text not null default 'Chat',
  cover_grad text not null default 'linear-gradient(135deg,#f51bd8,#f5841b)',
  message text not null default '',
  is_premium boolean not null default false,
  unlock_cost int not null default 0,
  is_live boolean not null default true
);

-- 3) Presence (who is in which room; delete = left; count = REAL online numbers)
create table if not exists room_presence (
  room_id text not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  last_seen timestamptz not null default now(),
  primary key (room_id, user_id)
);

-- 4) Wallet ledger (append-only; balance = sum(delta) per user — never edit rows)
create table if not exists wallet_ledger (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  delta int not null,
  reason text not null default '',
  ref text not null default '',
  created_at timestamptz not null default now()
);

-- 5) Top-up orders (manual QR: pending → approved/rejected by YOU)
create table if not exists topup_orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  package_id text not null,
  tokens int not null,
  amount_text text not null default '',
  method text not null,               -- 'maribank' | 'gcash' | 'maya'
  reference text not null default '', -- e.g. LIVESIFY-P300
  proof_url text,                      -- optional receipt screenshot (storage bucket)
  status text not null default 'pending',
  created_at timestamptz not null default now()
);

-- 6) Gifts sent.
-- Revenue split (internal accounting — NEVER shown in the app UI):
-- host keeps 56%, developer team keeps 44%. Enforced automatically by the
-- generated columns below, so every gift row carries its own split.
create table if not exists gift_logs (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  room_id text not null,
  gift_id text not null,
  cost int not null,
  host_share int generated always as ((round(cost * 0.56))::int) stored,
  platform_share int generated always as (cost - (round(cost * 0.56))::int) stored,
  created_at timestamptz not null default now()
);

-- Host payout summary (for YOUR eyes only — no app UI reads this).
create or replace view host_payouts as
  select room_id,
         count(*) as gifts,
         sum(cost) as gross_tokens,
         sum(host_share) as host_tokens,
         sum(platform_share) as platform_tokens
    from gift_logs
    group by room_id;

-- Payouts are internal: block all client roles, service_role (your server key) only.
revoke all on host_payouts from public, anon, authenticated;

-- 7) Room chat
create table if not exists room_messages (
  id bigint generated always as identity primary key,
  room_id text not null,
  user_id uuid references auth.users(id) on delete set null,
  username text not null default 'guest',
  body text not null,
  created_at timestamptz not null default now()
);

-- 8) Follows
create table if not exists follows (
  follower uuid not null references auth.users(id) on delete cascade,
  followed_host text not null,
  created_at timestamptz not null default now(),
  primary key (follower, followed_host)
);

-- Row Level Security (safe defaults)
alter table profiles enable row level security;
alter table rooms enable row level security;
alter table room_presence enable row level security;
alter table wallet_ledger enable row level security;
alter table topup_orders enable row level security;
alter table gift_logs enable row level security;
alter table room_messages enable row level security;
alter table follows enable row level security;

-- Everyone can see live rooms; signed-in users get their own rows; chat is readable.
create policy "rooms readable by all"
  on rooms for select using (true);
create policy "own profile readable"
  on profiles for select using (auth.uid() = id);
create policy "presence readable by all"
  on room_presence for select using (true);
create policy "presence writable by self"
  on room_presence for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "own ledger readable"
  on wallet_ledger for select using (auth.uid() = user_id);
create policy "own orders manageable"
  on topup_orders for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "own gifts writable+readable"
  on gift_logs for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "messages readable by all"
  on room_messages for select using (true);
create policy "messages writable by self"
  on room_messages for insert with check (auth.uid() = user_id);
create policy "own follows manageable"
  on follows for all using (auth.uid() = follower) with check (auth.uid() = follower);

-- NOTE: crediting tokens on approval is done by a small server-side step
-- (Supabase Edge Function or Database trigger + service_role). For manual QR,
-- simplest v1: you click 'approved' in Table Editor, then run:
--   insert into wallet_ledger (user_id, delta, reason, ref)
--   select user_id, tokens, 'top-up approved', reference from topup_orders where id = '<ORDER_ID>';
--   update profiles set tokens = tokens + (select tokens from topup_orders where id = '<ORDER_ID>')
--   where id = (select user_id from topup_orders where id = '<ORDER_ID>');
-- Tell me when the project exists and I'll build the one-click approve + auto-credit.
