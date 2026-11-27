-- Livesify Revenue Sharing Module — 50/50 Host / Developer (configurable).
-- Run AFTER schema.sql in Supabase Dashboard → SQL Editor.
-- All money is stored as INTEGER CENTAVOS (PHP*100). Percentages are NUMERIC.
-- Rounding policy: round half-up per calculation step; splits always sum exactly
-- (developer share = gross - host share). Never use float for money.
--
-- Tables: revenue_config (+audit), token_lots, gift_transactions,
-- gift_lot_consumption, host_ledger, developer_ledger, withdrawals, audit_log.
-- Server truth lives in the fn_* functions below (SECURITY DEFINER).
-- Clients get SELECT on their own rows only; all writes go through functions.

create extension if not exists pgcrypto;

-- ============================================================
-- 0) Retire the old hidden 56/44 prototype (replaced by this module).
--    gift_logs stays as a lightweight client event log (cost in tokens).
-- ============================================================
drop view if exists host_payouts;
alter table gift_logs drop column if exists host_share;
alter table gift_logs drop column if exists platform_share;

-- Hosts/admins need an identity. Viewers stay 'viewer'.
alter table profiles add column if not exists role text not null default 'viewer';
-- Top-up orders gain verification fields (verified peso truth for lots).
alter table topup_orders add column if not exists verified_centavos int;
alter table topup_orders add column if not exists base_tokens int;
alter table topup_orders add column if not exists bonus_tokens int not null default 0;
alter table topup_orders add column if not exists approved_at timestamptz;
alter table topup_orders add column if not exists approved_by uuid;

-- ============================================================
-- 1) Revenue configuration (one active row; changes are audited,
--    apply to future transactions only — past rows keep their pcts).
-- ============================================================
create table if not exists revenue_config (
  id bigint generated always as identity primary key,
  host_pct numeric(5,2) not null,
  dev_pct numeric(5,2) not null,
  min_withdrawal_centavos int not null default 50000,
  withdrawal_fee_centavos int not null default 0,
  is_active boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  constraint revenue_pct_check check (host_pct >= 0 and dev_pct >= 0 and host_pct + dev_pct = 100),
  constraint revenue_min_check check (min_withdrawal_centavos >= 0 and withdrawal_fee_centavos >= 0)
);

create table if not exists revenue_config_audit (
  id bigint generated always as identity primary key,
  admin_id uuid,
  prev_host_pct numeric(5,2),
  prev_dev_pct numeric(5,2),
  new_host_pct numeric(5,2) not null,
  new_dev_pct numeric(5,2) not null,
  created_at timestamptz not null default now()
);

-- Initial 50/50 (seed only if no active config exists).
insert into revenue_config (host_pct, dev_pct, min_withdrawal_centavos, withdrawal_fee_centavos, is_active)
select 50, 50, 50000, 0, true
where not exists (select 1 from revenue_config where is_active);

-- ============================================================
-- 2) Token lots (one per APPROVED top-up; FIFO consumption).
-- ============================================================
create table if not exists token_lots (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  topup_order_id uuid not null unique references topup_orders(id) on delete restrict,
  paid_centavos int not null check (paid_centavos > 0),
  base_tokens int not null check (base_tokens >= 0),
  bonus_tokens int not null default 0 check (bonus_tokens >= 0),
  total_tokens int not null check (total_tokens > 0),
  remaining_tokens int not null check (remaining_tokens >= 0),
  per_token_php numeric(18,6) not null,
  created_at timestamptz not null default now(),
  constraint lots_remaining_check check (remaining_tokens <= total_tokens)
);
create index if not exists token_lots_user_fifo on token_lots (user_id, created_at, id);

-- ============================================================
-- 3) Gift revenue transactions (financial truth; idempotent).
-- ============================================================
create table if not exists gift_transactions (
  id uuid primary key default gen_random_uuid(),
  idempotency_key text not null unique,
  sender_id uuid not null references auth.users(id) on delete cascade,
  room_id text not null,
  host_user_id uuid references auth.users(id) on delete set null,
  gift_id text not null,
  gift_name text not null default '',
  quantity int not null default 1 check (quantity > 0),
  tokens_spent int not null check (tokens_spent > 0),
  gross_centavos int not null check (gross_centavos >= 0),
  host_centavos int not null check (host_centavos >= 0),
  dev_centavos int not null check (dev_centavos >= 0),
  host_pct numeric(5,2) not null,
  dev_pct numeric(5,2) not null,
  status text not null default 'completed',
  reverses_id uuid references gift_transactions(id) on delete restrict,
  reversal_reason text,
  created_at timestamptz not null default now(),
  reversed_at timestamptz,
  constraint gift_status_check check (status in ('completed','reversed')),
  constraint gift_split_check check (host_centavos + dev_centavos = gross_centavos)
);
create index if not exists gift_tx_sender on gift_transactions (sender_id, created_at desc);
create index if not exists gift_tx_room on gift_transactions (room_id, created_at desc);

-- Which lots each gift consumed (FIFO proof).
create table if not exists gift_lot_consumption (
  id bigint generated always as identity primary key,
  gift_tx_id uuid not null references gift_transactions(id) on delete cascade,
  lot_id uuid not null references token_lots(id) on delete restrict,
  tokens_used int not null check (tokens_used > 0),
  value_centavos int not null check (value_centavos >= 0),
  created_at timestamptz not null default now(),
  unique (gift_tx_id, lot_id)
);

-- ============================================================
-- 4) Ledgers (immutable; balances are derived — never edited).
-- ============================================================
create table if not exists host_ledger (
  id bigint generated always as identity primary key,
  room_id text not null,
  host_user_id uuid references auth.users(id) on delete set null,
  gift_tx_id uuid references gift_transactions(id) on delete restrict,
  withdrawal_id uuid,
  kind text not null,
  amount_centavos int not null,
  status text not null,
  created_at timestamptz not null default now(),
  constraint host_kind_check check (kind in ('earn','reversal','reserve','release','payout')),
  constraint host_status_check check (status in ('available','pending','reserved','paid','reversed'))
);
create index if not exists host_ledger_room on host_ledger (room_id, created_at desc);

create table if not exists developer_ledger (
  id bigint generated always as identity primary key,
  gift_tx_id uuid references gift_transactions(id) on delete restrict,
  kind text not null,
  category text not null default '',
  amount_centavos int not null,
  note text not null default '',
  created_at timestamptz not null default now(),
  constraint dev_kind_check check (kind in ('earn','reversal','fee','tax','refund','expense','adjustment'))
);
create index if not exists dev_ledger_time on developer_ledger (created_at desc);

-- ============================================================
-- 5) Withdrawals (reserve → approve/reject → paid).
-- ============================================================
create table if not exists withdrawals (
  id uuid primary key default gen_random_uuid(),
  idempotency_key text not null unique,
  room_id text not null,
  host_user_id uuid references auth.users(id) on delete set null,
  gross_centavos int not null check (gross_centavos > 0),
  fee_centavos int not null default 0 check (fee_centavos >= 0),
  net_centavos int not null check (net_centavos >= 0),
  method text not null default '',
  account text not null default '',
  status text not null default 'requested',
  payout_ref text not null default '',
  requested_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz,
  paid_at timestamptz,
  constraint wd_status_check check (status in ('requested','approved','rejected','paid')),
  constraint wd_math_check check (net_centavos = gross_centavos - fee_centavos)
);
create index if not exists wd_room on withdrawals (room_id, requested_at desc);

alter table host_ledger drop constraint if exists host_withdrawal_fk;
alter table host_ledger add constraint host_withdrawal_fk
  foreign key (withdrawal_id) references withdrawals(id) on delete restrict;

-- ============================================================
-- 6) Audit log (every privileged action).
-- ============================================================
create table if not exists audit_log (
  id bigint generated always as identity primary key,
  actor uuid,
  action text not null,
  entity text not null default '',
  entity_id text not null default '',
  details jsonb not null default '{}',
  created_at timestamptz not null default now()
);
create index if not exists audit_time on audit_log (created_at desc);

-- ============================================================
-- 7) Reporting views (read-only; RLS applies per invoker).
-- ============================================================
create or replace view v_host_summary as
select
  gt.room_id as room_id,
  count(*)::bigint as gifts,
  coalesce(sum(gt.tokens_spent),0)::bigint as tokens_received,
  coalesce(sum(gt.gross_centavos),0)::bigint as gross_centavos,
  coalesce(sum(gt.host_centavos),0)::bigint as host_centavos,
  coalesce(sum(
    (select coalesce(sum(hl.amount_centavos),0) from host_ledger hl
     where hl.gift_tx_id = gt.id and hl.kind = 'earn')
  ),0)::bigint as lifetime_centavos
from gift_transactions gt
where gt.status = 'completed'
group by gt.room_id;

create or replace view v_host_available as
select
  room_id,
  coalesce(sum(amount_centavos),0)::bigint as available_centavos,
  coalesce(sum(case when status='reserved' then -amount_centavos else 0 end),0)::bigint as reserved_centavos
from host_ledger
group by room_id;

create or replace view v_revenue_daily as
select
  date_trunc('day', gt.created_at)::date as day,
  count(*)::bigint as gifts,
  coalesce(sum(gt.tokens_spent),0)::bigint as tokens_spent,
  coalesce(sum(gt.gross_centavos),0)::bigint as gross_centavos,
  coalesce(sum(gt.host_centavos),0)::bigint as host_centavos,
  coalesce(sum(gt.dev_centavos),0)::bigint as dev_centavos
from gift_transactions gt
where gt.status = 'completed'
group by 1;

-- ============================================================
-- 8) Row Level Security — clients read own rows; writes via functions.
-- ============================================================
alter table revenue_config enable row level security;
alter table revenue_config_audit enable row level security;
alter table token_lots enable row level security;
alter table gift_transactions enable row level security;
alter table gift_lot_consumption enable row level security;
alter table host_ledger enable row level security;
alter table developer_ledger enable row level security;
alter table withdrawals enable row level security;
alter table audit_log enable row level security;

revoke insert, update, delete on revenue_config, revenue_config_audit, token_lots,
  gift_transactions, gift_lot_consumption, host_ledger, developer_ledger,
  withdrawals, audit_log from anon, authenticated;

drop policy if exists "config readable by all" on revenue_config;
create policy "config readable by all" on revenue_config for select using (true);

drop policy if exists "own lots readable" on token_lots;
create policy "own lots readable" on token_lots
  for select using (auth.uid() = user_id);

drop policy if exists "own gifts readable" on gift_transactions;
create policy "own gifts readable" on gift_transactions
  for select using (auth.uid() = sender_id or auth.uid() = host_user_id);

drop policy if exists "own consumption readable" on gift_lot_consumption;
create policy "own consumption readable" on gift_lot_consumption
  for select using (exists (
    select 1 from gift_transactions gt
    where gt.id = gift_lot_consumption.gift_tx_id
      and (gt.sender_id = auth.uid() or gt.host_user_id = auth.uid())
  ));

drop policy if exists "own host ledger readable" on host_ledger;
create policy "own host ledger readable" on host_ledger
  for select using (auth.uid() = host_user_id);

drop policy if exists "own withdrawals readable" on withdrawals;
create policy "own withdrawals readable" on withdrawals
  for select using (auth.uid() = host_user_id);

-- developer_ledger + audit_log: no client policies (service_role / admin only).

-- ============================================================
-- 9) Functions — the ONLY writers. All atomic, idempotent, audited.
-- ============================================================

-- Approve a pending top-up: verify pesos, mint the FIFO lot, credit wallet.
create or replace function fn_approve_topup(
  p_order uuid, p_verified_centavos int, p_base int, p_bonus int, p_admin uuid default null
) returns uuid
language plpgsql security definer set search_path = public
as $$
declare
  v_order topup_orders%rowtype;
  v_total int;
  v_per numeric(18,6);
  v_lot uuid;
begin
  if p_verified_centavos is null or p_verified_centavos <= 0 then
    raise exception 'verified_amount_required';
  end if;
  if p_base is null or p_base < 0 or p_bonus is null or p_bonus < 0 then
    raise exception 'bad_token_amounts';
  end if;
  v_total := p_base + p_bonus;
  if v_total <= 0 then raise exception 'bad_token_amounts'; end if;

  select * into v_order from topup_orders where id = p_order for update;
  if not found then raise exception 'order_not_found'; end if;

  -- Idempotent: already approved → return the existing lot.
  select id into v_lot from token_lots where topup_order_id = p_order;
  if found then return v_lot; end if;

  if v_order.status <> 'pending' then raise exception 'order_not_pending'; end if;

  v_per := (p_verified_centavos::numeric / v_total::numeric)::numeric(18,6);

  insert into token_lots (user_id, topup_order_id, paid_centavos, base_tokens,
      bonus_tokens, total_tokens, remaining_tokens, per_token_php)
    values (v_order.user_id, p_order, p_verified_centavos, p_base, p_bonus,
      v_total, v_total, v_per)
    returning id into v_lot;

  update topup_orders
    set status = 'approved', verified_centavos = p_verified_centavos,
        base_tokens = p_base, bonus_tokens = p_bonus,
        approved_at = now(), approved_by = p_admin
    where id = p_order;

  insert into wallet_ledger (user_id, delta, reason, ref)
    values (v_order.user_id, v_total, 'top-up approved', v_order.reference);
  update profiles set tokens = tokens + v_total where id = v_order.user_id;

  insert into audit_log (actor, action, entity, entity_id, details)
    values (p_admin, 'topup.approved', 'topup_orders', p_order::text,
      jsonb_build_object('verified_centavos', p_verified_centavos,
        'base', p_base, 'bonus', p_bonus, 'lot', v_lot));
  return v_lot;
end $$;

-- Send a gift: FIFO consume lots, split gross by ACTIVE config, ledger both sides.
-- Returns the gift_transactions id. Duplicate idempotency key → original id.
create or replace function fn_send_gift(
  p_sender uuid, p_room text, p_host uuid, p_gift_id text, p_gift_name text,
  p_qty int, p_idem text
) returns uuid
language plpgsql security definer set search_path = public
as $$
declare
  v_existing uuid;
  v_gift_cost int := 0;
  v_need int;
  v_lot record;
  v_take int;
  v_portion int;
  v_gross int := 0;
  v_host int;
  v_dev int;
  v_cfg revenue_config%rowtype;
  v_gift uuid;
  v_balance int;
begin
  if p_idem is null or p_idem = '' then raise exception 'idempotency_required'; end if;
  if p_qty is null or p_qty < 1 then p_qty := 1; end if;

  select id into v_existing from gift_transactions where idempotency_key = p_idem;
  if found then return v_existing; end if;

  -- Gift costs come from the app's gift list; quantity multiplies a single gift.
  -- The caller passes total tokens; p_qty is informational for the dashboard.
  -- (Cost enforced client + server: server re-derives from gift id allowlist.)
  -- Gift costs mirror the app's 1.6-coin ladder (8 coins = ₱5 … 1600 = ₱1000).
  v_gift_cost := case p_gift_id
    when 'g1' then 8 when 'g2' then 16 when 'g3' then 32 when 'g4' then 80
    when 'g5' then 160 when 'g6' then 320 when 'g7' then 800 when 'g8' then 1600
    else -1 end;
  if v_gift_cost < 0 then raise exception 'unknown_gift'; end if;
  v_need := v_gift_cost * p_qty;

  select * into v_cfg from revenue_config where is_active order by id desc limit 1;
  if not found then raise exception 'no_revenue_config'; end if;

  select coalesce(sum(remaining_tokens),0) into v_balance
    from token_lots where user_id = p_sender;
  if v_balance < v_need then raise exception 'insufficient_balance'; end if;

  insert into gift_transactions (idempotency_key, sender_id, room_id, host_user_id,
      gift_id, gift_name, quantity, tokens_spent, gross_centavos, host_centavos,
      dev_centavos, host_pct, dev_pct, status)
    values (p_idem, p_sender, p_room, p_host, p_gift_id, coalesce(p_gift_name, p_gift_id),
      p_qty, v_need, 0, 0, 0, v_cfg.host_pct, v_cfg.dev_pct, 'completed')
    returning id into v_gift;

  for v_lot in
    select * from token_lots
    where user_id = p_sender and remaining_tokens > 0
    order by created_at, id
    for update
  loop
    exit when v_need <= 0;
    v_take := least(v_lot.remaining_tokens, v_need);
    -- Decimal-safe portion value: round half-up to centavos.
    v_portion := round(v_take::numeric * v_lot.paid_centavos::numeric
      / (v_lot.base_tokens + v_lot.bonus_tokens)::numeric)::int;
    update token_lots set remaining_tokens = remaining_tokens - v_take
      where id = v_lot.id;
    insert into gift_lot_consumption (gift_tx_id, lot_id, tokens_used, value_centavos)
      values (v_gift, v_lot.id, v_take, v_portion);
    v_gross := v_gross + v_portion;
    v_need := v_need - v_take;
  end loop;

  if v_need > 0 then raise exception 'insufficient_balance'; end if;

  v_host := round(v_gross::numeric * v_cfg.host_pct / 100)::int;
  v_dev := v_gross - v_host;

  update gift_transactions
    set gross_centavos = v_gross, host_centavos = v_host, dev_centavos = v_dev
    where id = v_gift;

  insert into wallet_ledger (user_id, delta, reason, ref)
    values (p_sender,
      -(select tokens_spent from gift_transactions where id = v_gift),
      'gift sent', p_gift_id);
  update profiles set tokens = tokens - (select tokens_spent from gift_transactions where id = v_gift)
    where id = p_sender;

  insert into host_ledger (room_id, host_user_id, gift_tx_id, kind, amount_centavos, status)
    values (p_room, p_host, v_gift, 'earn', v_host, 'available');
  insert into developer_ledger (gift_tx_id, kind, amount_centavos, note)
    values (v_gift, 'earn', v_dev, 'gift revenue share');

  -- Legacy compat: keep the lightweight event log row.
  insert into gift_logs (user_id, room_id, gift_id, cost)
    values (p_sender, p_room, p_gift_id,
      (select tokens_spent from gift_transactions where id = v_gift));

  insert into audit_log (actor, action, entity, entity_id, details)
    values (p_sender, 'gift.sent', 'gift_transactions', v_gift::text,
      jsonb_build_object('room', p_room, 'gift', p_gift_id, 'qty', p_qty,
        'gross', v_gross, 'host', v_host, 'dev', v_dev));
  return v_gift;
end $$;

-- Host requests a withdrawal: reserves balance (no double-spend via xact lock).
create or replace function fn_request_withdrawal(
  p_room text, p_host uuid, p_gross int, p_method text, p_account text, p_idem text
) returns uuid
language plpgsql security definer set search_path = public
as $$
declare
  v_existing uuid;
  v_cfg revenue_config%rowtype;
  v_avail int;
  v_fee int;
  v_wd uuid;
begin
  if p_idem is null or p_idem = '' then raise exception 'idempotency_required'; end if;
  select id into v_existing from withdrawals where idempotency_key = p_idem;
  if found then return v_existing; end if;
  if p_gross is null or p_gross <= 0 then raise exception 'bad_amount'; end if;

  perform pg_advisory_xact_lock(hashtext('wd:' || p_room));

  select * into v_cfg from revenue_config where is_active order by id desc limit 1;
  if not found then raise exception 'no_revenue_config'; end if;
  if p_gross < v_cfg.min_withdrawal_centavos then raise exception 'below_minimum'; end if;

  select coalesce(sum(amount_centavos),0) into v_avail
    from host_ledger where room_id = p_room;
  if v_avail < p_gross then raise exception 'insufficient_earnings'; end if;

  v_fee := least(v_cfg.withdrawal_fee_centavos, p_gross);
  insert into withdrawals (idempotency_key, room_id, host_user_id, gross_centavos,
      fee_centavos, net_centavos, method, account, status)
    values (p_idem, p_room, p_host, p_gross, v_fee, p_gross - v_fee,
      coalesce(p_method,''), coalesce(p_account,''), 'requested')
    returning id into v_wd;

  insert into host_ledger (room_id, host_user_id, withdrawal_id, kind, amount_centavos, status)
    values (p_room, p_host, v_wd, 'reserve', -p_gross, 'reserved');

  insert into audit_log (actor, action, entity, entity_id, details)
    values (p_host, 'withdrawal.requested', 'withdrawals', v_wd::text,
      jsonb_build_object('room', p_room, 'gross', p_gross, 'fee', v_fee));
  return v_wd;
end $$;

-- Admin decides a withdrawal: approve → paid, reject → release back to available.
create or replace function fn_decide_withdrawal(
  p_withdrawal uuid, p_approve boolean, p_admin uuid, p_payout_ref text default ''
) returns text
language plpgsql security definer set search_path = public
as $$
declare
  v_wd withdrawals%rowtype;
begin
  select * into v_wd from withdrawals where id = p_withdrawal for update;
  if not found then raise exception 'withdrawal_not_found'; end if;
  if v_wd.status <> 'requested' then raise exception 'withdrawal_not_pending'; end if;

  perform pg_advisory_xact_lock(hashtext('wd:' || v_wd.room_id));

  if p_approve then
    update withdrawals set status = 'paid', decided_by = p_admin,
      decided_at = now(), paid_at = now(), payout_ref = coalesce(p_payout_ref,'')
      where id = p_withdrawal;
    insert into host_ledger (room_id, host_user_id, withdrawal_id, kind, amount_centavos, status)
      values (v_wd.room_id, v_wd.host_user_id, p_withdrawal, 'payout', 0, 'paid');
    insert into audit_log (actor, action, entity, entity_id, details)
      values (p_admin, 'withdrawal.paid', 'withdrawals', p_withdrawal::text,
        jsonb_build_object('net', v_wd.net_centavos, 'ref', coalesce(p_payout_ref,'')));
    return 'paid';
  else
    update withdrawals set status = 'rejected', decided_by = p_admin, decided_at = now()
      where id = p_withdrawal;
    insert into host_ledger (room_id, host_user_id, withdrawal_id, kind, amount_centavos, status)
      values (v_wd.room_id, v_wd.host_user_id, p_withdrawal, 'release', v_wd.gross_centavos, 'available');
    insert into audit_log (actor, action, entity, entity_id, details)
      values (p_admin, 'withdrawal.rejected', 'withdrawals', p_withdrawal::text, '{}');
    return 'rejected';
  end if;
end $$;

-- Reverse a completed gift: original preserved; reversal entries offset both sides.
create or replace function fn_reverse_gift(
  p_gift uuid, p_reason text, p_admin uuid
) returns uuid
language plpgsql security definer set search_path = public
as $$
declare
  v_g gift_transactions%rowtype;
  v_con gift_lot_consumption%rowtype;
begin
  select * into v_g from gift_transactions where id = p_gift for update;
  if not found then raise exception 'gift_not_found'; end if;
  if v_g.status = 'reversed' then return p_gift; end if; -- idempotent
  if v_g.status <> 'completed' then raise exception 'gift_not_reversible'; end if;

  update gift_transactions set status = 'reversed', reversed_at = now(),
    reversal_reason = coalesce(p_reason,'') where id = p_gift;

  -- Restore consumed tokens to their original lots.
  for v_con in select * from gift_lot_consumption where gift_tx_id = p_gift loop
    update token_lots set remaining_tokens = remaining_tokens + v_con.tokens_used
      where id = v_con.lot_id;
  end loop;

  insert into wallet_ledger (user_id, delta, reason, ref)
    values (v_g.sender_id, v_g.tokens_spent, 'gift reversed', v_g.gift_id);
  update profiles set tokens = tokens + v_g.tokens_spent where id = v_g.sender_id;

  -- Host/dev reversal entries (may drive a host negative if already withdrawn —
  -- that negative IS the recorded recovery adjustment, never a silent edit).
  insert into host_ledger (room_id, host_user_id, gift_tx_id, kind, amount_centavos, status)
    values (v_g.room_id, v_g.host_user_id, p_gift, 'reversal', -v_g.host_centavos, 'reversed');
  insert into developer_ledger (gift_tx_id, kind, amount_centavos, note)
    values (p_gift, 'reversal', -v_g.dev_centavos, coalesce(p_reason,''));

  insert into audit_log (actor, action, entity, entity_id, details)
    values (p_admin, 'gift.reversed', 'gift_transactions', p_gift::text,
      jsonb_build_object('reason', coalesce(p_reason,'')));
  return p_gift;
end $$;

-- Admin changes the split: validated, audited, future-only.
create or replace function fn_set_revenue_config(
  p_host_pct numeric, p_admin uuid, p_min_withdrawal int default null, p_fee int default null
) returns bigint
language plpgsql security definer set search_path = public
as $$
declare
  v_prev revenue_config%rowtype;
  v_new_id bigint;
  v_dev numeric(5,2);
begin
  if p_host_pct is null or p_host_pct < 0 or p_host_pct > 100 then
    raise exception 'bad_percentage';
  end if;
  v_dev := (100 - p_host_pct)::numeric(5,2);
  select * into v_prev from revenue_config where is_active order by id desc limit 1;

  update revenue_config set is_active = false where is_active;

  insert into revenue_config (host_pct, dev_pct, min_withdrawal_centavos,
      withdrawal_fee_centavos, is_active, created_by)
    values (p_host_pct::numeric(5,2), v_dev,
      coalesce(p_min_withdrawal, coalesce(v_prev.min_withdrawal_centavos, 50000)),
      coalesce(p_fee, coalesce(v_prev.withdrawal_fee_centavos, 0)),
      true, p_admin)
    returning id into v_new_id;

  insert into revenue_config_audit (admin_id, prev_host_pct, prev_dev_pct,
      new_host_pct, new_dev_pct)
    values (p_admin, v_prev.host_pct, v_prev.dev_pct, p_host_pct::numeric(5,2), v_dev);

  insert into audit_log (actor, action, entity, entity_id, details)
    values (p_admin, 'config.changed', 'revenue_config', v_new_id::text,
      jsonb_build_object('prev_host', v_prev.host_pct, 'new_host', p_host_pct));
  return v_new_id;
end $$;

-- Lock down function execution to authenticated callers (service_role bypasses).
revoke all on function
  fn_approve_topup(uuid,int,int,int,uuid),
  fn_send_gift(uuid,text,uuid,text,text,int,text),
  fn_request_withdrawal(text,uuid,int,text,text,text),
  fn_decide_withdrawal(uuid,boolean,uuid,text),
  fn_reverse_gift(uuid,text,uuid),
  fn_set_revenue_config(numeric,uuid,int,int)
  from public, anon;
grant execute on function
  fn_approve_topup(uuid,int,int,int,uuid),
  fn_send_gift(uuid,text,uuid,text,text,int,text),
  fn_request_withdrawal(text,uuid,int,text,text,text),
  fn_decide_withdrawal(uuid,boolean,uuid,text),
  fn_reverse_gift(uuid,text,uuid),
  fn_set_revenue_config(numeric,uuid,int,int)
  to authenticated;
