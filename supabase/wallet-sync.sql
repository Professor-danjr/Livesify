-- Livesify wallet sync (run ONCE in Supabase Dashboard → SQL Editor,
-- AFTER schema.sql, revenue.sql, auth-policies.sql, developer-account.sql,
-- topup-approval.sql).
--
-- Fixes: "approved top-up shows a pop-up but no coins arrive."
-- Root cause: approving credited profiles.tokens on the server, but the app
-- wallet only read localStorage — nothing ever copied the server balance down,
-- and gifts only spent the local copy (which the next sync would overwrite,
-- minting free coins). This file makes the SERVER the single source of truth:
--
-- 1) fn_approve_topup_order(order) — developer-only, ATOMIC: ledger insert +
--    profiles.tokens credit + order → approved + user notification, all in one
--    transaction. No more read-modify-write race, no half-approved orders.
--    (Named distinctly from revenue.sql's lot-based fn_approve_topup so both
--    can coexist; the app uses this one.)
-- 2) fn_spend_coins(amount, reason, ref) — any logged-in user spends their OWN
--    coins only (server checks the balance, rejects overdrafts). The app calls
--    this after every gift so server and screen can never drift apart.
-- 3) profiles added to supabase_realtime, so the buyer's coin balance ticks up
--    LIVE the moment the developer approves (no refresh needed).
--
-- No client RLS changes needed: both functions are SECURITY DEFINER and check
-- rights internally (approve = developer only, spend = own balance only).

-- 1) Live balance sync: approve → buyer's screen updates instantly.
do $$
begin
  alter publication supabase_realtime add table public.profiles;
exception
  when duplicate_object then null;
end $$;

-- 2) Atomic top-up approval (developer only).
create or replace function public.fn_approve_topup_order(p_order uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  o record;
  newbal int;
begin
  if not public.is_developer() then
    raise exception 'developer only';
  end if;
  select * into o from public.topup_orders where id = p_order;
  if not found then
    raise exception 'order_not_found';
  end if;
  if o.status <> 'pending' then
    raise exception 'order_not_pending';
  end if;
  if coalesce(o.tokens, 0) <= 0 then
    raise exception 'bad_token_amount';
  end if;

  insert into public.wallet_ledger (user_id, delta, reason, ref)
  values (o.user_id, o.tokens, 'top-up approved', coalesce(o.reference, ''));

  update public.profiles
  set tokens = coalesce(tokens, 0) + o.tokens
  where id = o.user_id;

  update public.topup_orders
  set status = 'approved', decided_by = auth.uid(), decided_at = now()
  where id = p_order;

  insert into public.notifications (user_id, kind, title, body)
  values (o.user_id, 'approved', 'Top-up approved',
    '+' || o.tokens || ' coins are now in your account. Enjoy! 🪙');

  select tokens into newbal from public.profiles where id = o.user_id;
  return jsonb_build_object('tokens', o.tokens, 'balance', newbal);
end;
$$;

revoke all on function public.fn_approve_topup_order(uuid) from public, anon;
grant execute on function public.fn_approve_topup_order(uuid) to authenticated;

-- 3) User spends their own coins (gifts). Server rejects overdrafts, so the
-- app balance can never go negative no matter what the client does.
create or replace function public.fn_spend_coins(p_amount int, p_reason text default 'gift', p_ref text default '')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  bal int;
begin
  if coalesce(p_amount, 0) <= 0 then
    raise exception 'bad_amount';
  end if;
  select tokens into bal from public.profiles where id = auth.uid();
  if not found then
    raise exception 'no_profile';
  end if;
  if bal < p_amount then
    raise exception 'insufficient_balance';
  end if;

  insert into public.wallet_ledger (user_id, delta, reason, ref)
  values (auth.uid(), -p_amount, coalesce(p_reason, 'gift'), coalesce(p_ref, ''));

  update public.profiles
  set tokens = tokens - p_amount
  where id = auth.uid();

  select tokens into bal from public.profiles where id = auth.uid();
  return jsonb_build_object('spent', p_amount, 'balance', bal);
end;
$$;

revoke all on function public.fn_spend_coins(int, text, text) from public, anon;
grant execute on function public.fn_spend_coins(int, text, text) to authenticated;
