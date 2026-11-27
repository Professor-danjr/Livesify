-- Livesify room discovery (run ONCE in Supabase Dashboard → SQL Editor,
-- AFTER schema.sql + revenue.sql). Lets every viewer see live rooms.
--
-- MVP trust model: the anon key may insert/update/delete room rows (no login
-- yet), but ids are random and unguessable. When auth is wired, tighten these
-- policies to auth.uid()-owned rows.

-- 1) Columns the discovery code needs.
alter table rooms add column if not exists lk_name text;
alter table rooms add column if not exists updated_at timestamptz not null default now();

-- 2) Write access for the anon key (read access already exists: "rooms readable by all").
create policy "rooms insertable by all (mvp)"
  on rooms for insert
  with check (
    is_live = true
    and char_length(id) <= 64
    and char_length(coalesce(lk_name, '')) <= 64
    and char_length(coalesce(host_name, '')) <= 60
  );
create policy "rooms updatable by all (mvp)"
  on rooms for update using (true);
create policy "rooms deletable by all (mvp)"
  on rooms for delete using (true);

-- 3) Realtime fan-out (optional — the app also polls every 20s).
-- If this line errors with "already a member", ignore it and keep going.
alter publication supabase_realtime add table rooms;
