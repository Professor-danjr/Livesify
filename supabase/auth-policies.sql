-- Livesify auth policies (run ONCE in Supabase Dashboard → SQL Editor,
-- AFTER schema.sql). Lets a signed-in user create + update their OWN profile
-- row (needed at signup). Everything else already has what it needs:
-- room_messages (read all / insert own), gift_logs (own rows), topup_orders.

create policy "own profile writable"
  on profiles for insert
  with check (auth.uid() = id);

create policy "own profile updatable"
  on profiles for update
  using (auth.uid() = id)
  with check (auth.uid() = id);
