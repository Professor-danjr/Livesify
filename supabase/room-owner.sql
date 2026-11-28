-- Livesify room ownership (run ONCE in Supabase Dashboard → SQL Editor,
-- AFTER schema.sql + room-discovery.sql).
--
-- Tags each live room with its host's auth user id, so the app can tell
-- YOUR room apart from other people's rooms — even after a reload, a
-- killed tab, or pressing back without tapping End Live. Your own room
-- then reopens in the HOST view (with End Live) instead of a stuck
-- viewer view. Stale rows from crashed sessions are safe to delete:
-- the app only removes YOUR rows whose heartbeat is older than ~90s
-- (a room you're actively publishing always has a fresh heartbeat).

alter table rooms add column if not exists user_id uuid;
