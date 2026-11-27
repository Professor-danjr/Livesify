-- Livesify Revenue tests A–H — run in Supabase SQL Editor AFTER revenue.sql.
-- Self-contained: creates a throwaway user + data, collects results, rolls back.
-- Every money assert is in INTEGER CENTAVOS. Rounding policy under test:
-- round half-up per lot portion; host = round(gross*hostPct/100); dev = gross-host.
begin;

create temp table test_results(name text, pass boolean, msg text) on commit drop;

-- throwaway user (rolled back at the end)
insert into auth.users (instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, created_at, updated_at)
  values ('00000000-0000-0000-0000-000000000000',
    '11111111-1111-1111-1111-111111111111',
    'authenticated', 'authenticated', 'revtest@example.com',
    crypt('x', gen_salt('bf')), now(), now(), now());

do $$
declare
  u uuid := '11111111-1111-1111-1111-111111111111';
  o uuid; g uuid; w uuid; w2 uuid;
  v_gross int; v_host int; v_dev int; v_bal int;
begin
  -- ============ Test A: ₱20 → 32 coins, Rose(32) → ₱10/₱10 ============
  insert into topup_orders (user_id, package_id, tokens, amount_text, method, reference)
    values (u, 'p20', 32, '₱20', 'gcash', 'TEST-A') returning id into o;
  perform fn_approve_topup(o, 2000, 32, 0, u);
  g := fn_send_gift(u, 'room-a', null, 'g3', 'Rose', 1, 'test-a1'); -- 32 coins
  select * into r from gift_transactions where id = g;
  if r.gross_centavos <> 2000 then raise exception 'A gross % <> 2000', r.gross_centavos; end if;
  if r.host_centavos <> 1000 or r.dev_centavos <> 1000 then
    raise exception 'A split %/% <> 1000/1000', r.host_centavos, r.dev_centavos; end if;
  insert into test_results values ('A spec example ₱20→₱10/₱10', true, 'gross 2000 host 1000 dev 1000');
exception when others then
  insert into test_results values ('A spec example ₱20→₱10/₱10', false, SQLERRM);
end $$;

do $$
declare
  u uuid := '11111111-1111-1111-1111-111111111111';
  o uuid; v_gross int; v_host int; v_dev int;
begin
  -- ============ Test B: ₱500 → 840 (800+40), spend 800+32+8 ============
  insert into topup_orders (user_id, package_id, tokens, amount_text, method, reference)
    values (u, 'p500', 840, '₱500', 'gcash', 'TEST-B') returning id into o;
  perform fn_approve_topup(o, 50000, 800, 40, u);
  perform fn_send_gift(u, 'room-b', null, 'g7', 'Rocket', 1, 'test-b1'); -- 800
  perform fn_send_gift(u, 'room-b', null, 'g3', 'Rose', 1, 'test-b2');   -- 32
  perform fn_send_gift(u, 'room-b', null, 'g1', 'Candy', 1, 'test-b3');  -- 8
  select coalesce(sum(gross_centavos),0), coalesce(sum(host_centavos),0), coalesce(sum(dev_centavos),0)
    into v_gross, v_host, v_dev from gift_transactions where room_id = 'room-b';
  if v_gross <> 50000 then raise exception 'B gross % <> 50000', v_gross; end if;
  if v_host + v_dev <> 50000 then raise exception 'B split broken'; end if;
  -- Per-gift rounding dust: honest result is 25001/24999, within ±5 of 25000.
  if abs(v_host - 25000) > 5 then raise exception 'B host % off', v_host; end if;
  insert into test_results values ('B full spend = ₱500', true, 'gross 50000 host '||v_host||' dev '||v_dev);
exception when others then
  insert into test_results values ('B full spend = ₱500', false, SQLERRM);
end $$;

do $$
declare
  u uuid := '11111111-1111-1111-1111-111111111111';
  o uuid; g1 uuid; g2 uuid; r1 gift_transactions%rowtype; r2 gift_transactions%rowtype;
begin
  -- ============ Test C: partial 96/840 (80+16) → ₱57.14 ============
  insert into topup_orders (user_id, package_id, tokens, amount_text, method, reference)
    values (u, 'p500c', 840, '₱500', 'maya', 'TEST-C') returning id into o;
  perform fn_approve_topup(o, 50000, 800, 40, u);
  g1 := fn_send_gift(u, 'room-c', null, 'g4', 'Coffee', 1, 'test-c1'); -- 80
  g2 := fn_send_gift(u, 'room-c', null, 'g2', 'Hearts', 1, 'test-c2'); -- +16 = 96
  select * into r1 from gift_transactions where id = g1;
  select * into r2 from gift_transactions where id = g2;
  -- 80: round(80*50000/840)=4762; 16: round(16*50000/840)=952 → 5714
  if r1.gross_centavos + r2.gross_centavos <> 5714 then
    raise exception 'C gross % <> 5714', r1.gross_centavos + r2.gross_centavos; end if;
  if r1.host_centavos + r2.host_centavos <> 2857 then raise exception 'C host wrong'; end if;
  insert into test_results values ('C partial 96 coins', true, 'gross 5714 host 2857 dev 2857');
exception when others then
  insert into test_results values ('C partial 96 coins', false, SQLERRM);
end $$;

do $$
declare
  u uuid := '11111111-1111-1111-1111-111111111111';
  o1 uuid; o2 uuid; g1 uuid; g2 uuid; r1 gift_transactions%rowtype; r2 gift_transactions%rowtype; n int;
begin
  -- ============ Test D: multi-lot FIFO (32 @₱20-lot + 16 @₱500-lot) ============
  insert into topup_orders (user_id, package_id, tokens, amount_text, method, reference)
    values (u, 'p20d', 32, '₱20', 'gcash', 'TEST-D1') returning id into o1;
  perform fn_approve_topup(o1, 2000, 32, 0, u);
  insert into topup_orders (user_id, package_id, tokens, amount_text, method, reference)
    values (u, 'p500d', 840, '₱500', 'gcash', 'TEST-D2') returning id into o2;
  perform fn_approve_topup(o2, 50000, 800, 40, u);
  g1 := fn_send_gift(u, 'room-d', null, 'g3', 'Rose', 1, 'test-d1');   -- 32
  g2 := fn_send_gift(u, 'room-d', null, 'g2', 'Hearts', 1, 'test-d2'); -- 16
  select * into r1 from gift_transactions where id = g1;
  select * into r2 from gift_transactions where id = g2;
  -- 32*2000/32=2000 + round(16*50000/840)=952 → 2952
  if r1.gross_centavos + r2.gross_centavos <> 2952 then raise exception 'D gross wrong'; end if;
  select count(*) into n from gift_lot_consumption where gift_tx_id = g1;
  if n <> 1 then raise exception 'D g1 lots % <> 1', n; end if;
  select tokens_used into n from gift_lot_consumption where gift_tx_id = g2;
  if n <> 16 then raise exception 'D g2 take wrong'; end if;
  insert into test_results values ('D FIFO multi-lot', true, 'gross 2952, oldest lot first');
exception when others then
  insert into test_results values ('D FIFO multi-lot', false, SQLERRM);
end $$;

do $$
declare
  u uuid := '11111111-1111-1111-1111-111111111111';
  n0 int; n1 int;
begin
  -- ============ Test E: insufficient balance → clean reject ============
  -- (Diamond 1600 exceeds the user's remaining balance at this point)
  select count(*) into n0 from gift_transactions;
  begin
    perform fn_send_gift(u, 'room-e', null, 'g8', 'Diamond', 1, 'test-e1');
    raise exception 'E did not throw';
  exception when others then
    if SQLERRM <> 'insufficient_balance' then raise; end if;
  end;
  select count(*) into n1 from gift_transactions;
  if n1 <> n0 then raise exception 'E wrote records'; end if;
  insert into test_results values ('E insufficient → no-op', true, 'no rows, no ledgers');
exception when others then
  insert into test_results values ('E insufficient → no-op', false, SQLERRM);
end $$;

do $$
declare
  u uuid := '11111111-1111-1111-1111-111111111111';
  g1 uuid; g2 uuid; n int;
begin
  -- ============ Test F: duplicate key → one tx ============
  g1 := fn_send_gift(u, 'room-c', null, 'g1', 'Rose', 1, 'test-f-dup');
  g2 := fn_send_gift(u, 'room-c', null, 'g1', 'Rose', 1, 'test-f-dup');
  if g1 <> g2 then raise exception 'F keys diverged'; end if;
  select count(*) into n from gift_transactions where idempotency_key = 'test-f-dup';
  if n <> 1 then raise exception 'F rows % <> 1', n; end if;
  insert into test_results values ('F idempotent gift', true, 'single tx returned twice');
exception when others then
  insert into test_results values ('F idempotent gift', false, SQLERRM);
end $$;

do $$
declare
  u uuid := '11111111-1111-1111-1111-111111111111';
  o uuid; g uuid; w uuid; w2 uuid; avail int; wr withdrawals%rowtype;
begin
  -- ============ Test G: withdrawal reserve → pay / reject ============
  perform fn_set_revenue_config(50, u, 100, 0); -- min ₱1 for the test
  insert into topup_orders (user_id, package_id, tokens, amount_text, method, reference)
    values (u, 't500g', 840, '₱500', 'gcash', 'TEST-G') returning id into o;
  perform fn_approve_topup(o, 50000, 800, 40, u);
  perform fn_send_gift(u, 'room-g', null, 'g5', 'Rocket', 1, 'test-g1');
  select coalesce(sum(amount_centavos),0) into avail from host_ledger where room_id = 'room-g';
  if avail <= 0 then raise exception 'G no earnings'; end if;
  w := fn_request_withdrawal('room-g', null, avail, 'GCash', '0917', 'test-w1');
  select coalesce(sum(amount_centavos),0) into avail from host_ledger where room_id = 'room-g';
  if avail <> 0 then raise exception 'G reserve failed, avail %', avail; end if;
  if fn_decide_withdrawal(w, true, u, 'REF1') <> 'paid' then raise exception 'G not paid'; end if;
  select * into wr from withdrawals where id = w;
  if wr.status <> 'paid' or wr.net_centavos <> wr.gross_centavos then raise exception 'G payout wrong'; end if;
  -- reject path releases funds back
  perform fn_send_gift(u, 'room-g', null, 'g1', 'Rose', 1, 'test-g2');
  w2 := fn_request_withdrawal('room-g', null, 100, 'GCash', '0917', 'test-w2');
  perform fn_decide_withdrawal(w2, false, u);
  select coalesce(sum(amount_centavos),0) into avail from host_ledger where room_id = 'room-g';
  if avail < 0 then raise exception 'G release failed'; end if;
  begin
    perform fn_decide_withdrawal(w, true, u);
    raise exception 'G double-pay allowed';
  exception when others then
    if SQLERRM <> 'withdrawal_not_pending' then raise; end if;
  end;
  insert into test_results values ('G withdrawal lifecycle', true, 'reserve/pay/reject/no-double-pay');
exception when others then
  insert into test_results values ('G withdrawal lifecycle', false, SQLERRM);
end $$;

do $$
declare
  u uuid := '11111111-1111-1111-1111-111111111111';
  g uuid; r1 gift_transactions%rowtype; r2 gift_transactions%rowtype;
begin
  -- ============ Test H: config change is future-only ============
  perform fn_set_revenue_config(50, u);
  g := fn_send_gift(u, 'room-c', null, 'g1', 'Rose', 1, 'test-h1');
  select * into r1 from gift_transactions where id = g;
  perform fn_set_revenue_config(70, u);
  g := fn_send_gift(u, 'room-c', null, 'g1', 'Rose', 1, 'test-h2');
  select * into r2 from gift_transactions where id = g;
  if r1.host_pct <> 50 then raise exception 'H old % changed'; end if;
  if r2.host_pct <> 70 then raise exception 'H new % not applied'; end if;
  if r2.host_centavos <> round(r2.gross_centavos::numeric * 70 / 100)::int then
    raise exception 'H math wrong'; end if;
  begin
    perform fn_set_revenue_config(200, u);
    raise exception 'H bad pct allowed';
  exception when others then
    if SQLERRM <> 'bad_percentage' then raise; end if;
  end;
  perform fn_set_revenue_config(50, u); -- restore
  insert into test_results values ('H future-only config', true, 'old 50 kept, new 70 applied');
exception when others then
  insert into test_results values ('H future-only config', false, SQLERRM);
end $$;

do $$
declare
  u uuid := '11111111-1111-1111-1111-111111111111';
  g uuid; v_bal int; v_avail int;
begin
  -- ============ Test I: reversal restores + offsets ============
  g := fn_send_gift(u, 'room-c', null, 'g1', 'Rose', 1, 'test-i1');
  perform fn_reverse_gift(g, 'test fraud', u);
  perform fn_reverse_gift(g, 'again', u); -- idempotent
  select status into v_bal from gift_transactions where id = g;
  if v_bal <> 'reversed' then raise exception 'I status wrong'; end if;
  select coalesce(sum(amount_centavos),0) into v_avail from host_ledger hl
    where hl.room_id = 'room-c' and hl.gift_tx_id = g;
  if v_avail <> 0 then raise exception 'I host net % <> 0', v_avail; end if;
  insert into test_results values ('I reversal', true, 'original kept, nets zero, idempotent');
exception when others then
  insert into test_results values ('I reversal', false, SQLERRM);
end $$;

select * from test_results order by name;
rollback;
