-- Let Me Know v3 - share a live route with a friend.
-- Run once in the Supabase dashboard: SQL Editor -> New query -> paste -> Run.
--
-- A student walking a route can send a friend a link. The link holds a random id; anyone with it
-- (no account needed) sees the route, the stops, the student's last position and their arrival
-- time, until the student ends the route or stops sharing. Sharing ends on its own after 30 minutes
-- without a location update, and links stop working after a day.

create table if not exists public.route_shares (
  id          uuid primary key,                       -- random, made by the app; it is the link
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  sharer_name text,                                   -- first name, shown to the friend
  stops       jsonb not null default '[]',            -- [{ name, lat, lng }], in order
  path        jsonb not null default '[]',            -- [[lat, lng], ...]
  lat         double precision,                       -- the student's last known position
  lng         double precision,
  eta         timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  ended_at    timestamptz
);

alter table public.route_shares enable row level security;
drop policy if exists "students manage their own shares" on public.route_shares;
create policy "students manage their own shares" on public.route_shares
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
grant select, insert, update on public.route_shares to authenticated;

create or replace function public.touch_route_share()
returns trigger language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists touch_route_share on public.route_shares;
create trigger touch_route_share before update on public.route_shares
  for each row execute function public.touch_route_share();

-- What a friend with the link sees. The position is hidden once sharing has ended.
create or replace function public.route_share(share_id uuid)
returns table (
  sharer_name text, stops jsonb, path jsonb, lat double precision, lng double precision,
  eta timestamptz, updated_at timestamptz, ended boolean
)
language sql stable security definer set search_path = public
as $$
  select s.sharer_name, s.stops, s.path,
         case when l.live then s.lat end, case when l.live then s.lng end,
         s.eta, s.updated_at, not l.live
  from public.route_shares s
  cross join lateral (select s.ended_at is null and s.updated_at > now() - interval '30 minutes') as l(live)
  where s.id = share_id and s.created_at > now() - interval '1 day'
$$;
revoke all on function public.route_share(uuid) from public;
grant execute on function public.route_share(uuid) to anon, authenticated;
