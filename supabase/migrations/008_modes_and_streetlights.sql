-- Let Me Know v3 - travel modes on shared trips, each campus's own streetlights, and bus and train ratings.
-- Run once in the Supabase dashboard: SQL Editor -> New query -> paste -> Run.

-- --- Shared trips: how the student is getting there ------------------------
alter table public.route_shares add column if not exists mode text not null default 'walk'
  check (mode in ('walk', 'bike', 'car', 'bus', 'train'));

-- Stops now carry { name, lat, lng, eta, arrived }; a friend sees the time to each one.
drop function if exists public.route_share(uuid);
create function public.route_share(share_id uuid)
returns table (
  sharer_name text, mode text, stops jsonb, path jsonb, lat double precision, lng double precision,
  eta timestamptz, updated_at timestamptz, ended boolean
)
language sql stable security definer set search_path = public
as $$
  select s.sharer_name, s.mode, s.stops, s.path,
         case when l.live then s.lat end, case when l.live then s.lng end,
         s.eta, s.updated_at, not l.live
  from public.route_shares s
  cross join lateral (select s.ended_at is null and s.updated_at > now() - interval '30 minutes') as l(live)
  where s.id = share_id and s.created_at > now() - interval '1 day'
$$;
revoke all on function public.route_share(uuid) from public;
grant execute on function public.route_share(uuid) to anon, authenticated;

-- --- Streetlights for every campus -----------------------------------------
-- The campus-streetlights Edge Function finds the city or county's open streetlight dataset near
-- campus and saves the lights to the public "streetlights" storage bucket as <domain>.json
-- ([[lat, lng, wattage], ...]). Where no government dataset exists it uses OpenStreetMap's
-- mapped street lamps instead, and says so in streetlights_source.
alter table public.campuses add column if not exists streetlights_status text not null default 'pending'
  check (streetlights_status in ('pending', 'generating', 'ready', 'none', 'failed'));
alter table public.campuses add column if not exists streetlights_source text;   -- "City of Palo Alto open data"
alter table public.campuses add column if not exists streetlights_url text;      -- the dataset's page
alter table public.campuses add column if not exists streetlights_count integer;
alter table public.campuses add column if not exists streetlights_updated_at timestamptz;

insert into storage.buckets (id, name, public) values ('streetlights', 'streetlights', true)
on conflict (id) do update set public = true;

-- Lets the Edge Function claim a campus's streetlight lookup, like claim_campus.
create or replace function public.claim_streetlights(target text)
returns boolean language sql security definer set search_path = public
as $$
  with claimed as (
    update public.campuses set streetlights_status = 'generating', streetlights_updated_at = now()
    where domain = target and status = 'ready'
      and (streetlights_status in ('pending', 'failed')
           or (streetlights_status = 'generating' and streetlights_updated_at < now() - interval '10 minutes'))
    returning 1
  )
  select exists (select 1 from claimed)
$$;
revoke all on function public.claim_streetlights(text) from public, anon, authenticated;
grant execute on function public.claim_streetlights(text) to service_role;

-- UC Berkeley's lights ship inside the apps (City of Berkeley dataset dz4s-un9u).
update public.campuses set
  streetlights_status = 'ready',
  streetlights_source = 'City of Berkeley open data',
  streetlights_url = 'https://data.cityofberkeley.info/d/dz4s-un9u',
  streetlights_updated_at = now()
where domain = 'berkeley.edu';

-- --- Buses and trains: riders' ratings and live positions ------------------
-- While on a bus or train, a student can rate how crowded and how clean it is (1 to 5). Others
-- see only each line's averages over the last 60 days, never who rated.
create table if not exists public.transit_ratings (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  campus      text not null default public.my_campus(),
  line_key    text not null,        -- vehicle type and line, e.g. "BUS:51B"
  line_name   text,                 -- "Bus 51B"
  crowdedness smallint not null check (crowdedness between 1 and 5),   -- 1 empty .. 5 packed
  cleanliness smallint not null check (cleanliness between 1 and 5),   -- 1 dirty .. 5 spotless
  created_at  timestamptz not null default now()
);
alter table public.transit_ratings enable row level security;
drop policy if exists "students rate rides" on public.transit_ratings;
create policy "students rate rides" on public.transit_ratings
  for insert to authenticated with check (user_id = auth.uid() and campus = public.my_campus());
grant insert (line_key, line_name, crowdedness, cleanliness) on public.transit_ratings to authenticated;

create or replace function public.transit_line_scores(keys text[])
returns table (line_key text, crowdedness numeric, cleanliness numeric, ratings bigint)
language sql stable security definer set search_path = public
as $$
  select r.line_key, round(avg(r.crowdedness), 1), round(avg(r.cleanliness), 1), count(*)
  from public.transit_ratings r
  where r.campus = public.my_campus() and r.line_key = any(keys) and r.created_at > now() - interval '60 days'
  group by r.line_key
$$;
revoke all on function public.transit_line_scores(text[]) from public, anon;
grant execute on function public.transit_line_scores(text[]) to authenticated;

-- Students on a bus or train who share their location anonymously send where the vehicle is,
-- so others waiting for that line see when it will really reach their stop. A ping carries a
-- random id for the ride, not the student, and pings are kept for an hour.
create table if not exists public.transit_pings (
  id         bigint generated always as identity primary key,
  ride_id    uuid not null,
  campus     text not null default public.my_campus(),
  line_key   text not null,
  headsign   text,
  lat        double precision not null,
  lng        double precision not null,
  created_at timestamptz not null default now()
);
create index if not exists transit_pings_line on public.transit_pings (campus, line_key, created_at);
alter table public.transit_pings enable row level security;
drop policy if exists "riders send pings" on public.transit_pings;
create policy "riders send pings" on public.transit_pings
  for insert to authenticated with check (campus = public.my_campus());
grant insert (ride_id, line_key, headsign, lat, lng) on public.transit_pings to authenticated;

create or replace function public.live_vehicles(key text, toward text)
returns table (ride_id uuid, lat double precision, lng double precision, created_at timestamptz)
language sql stable security definer set search_path = public
as $$
  select p.ride_id, p.lat, p.lng, p.created_at
  from public.transit_pings p
  where p.campus = public.my_campus() and p.line_key = key
    and (toward is null or p.headsign = toward)
    and p.created_at > now() - interval '3 minutes'
  order by p.created_at
$$;
revoke all on function public.live_vehicles(text, text) from public, anon;
grant execute on function public.live_vehicles(text, text) to authenticated;

create or replace function public.forget_old_pings()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  delete from public.transit_pings where created_at < now() - interval '1 hour';
  return null;
end;
$$;
drop trigger if exists forget_old_pings on public.transit_pings;
create trigger forget_old_pings after insert on public.transit_pings
  for each statement execute function public.forget_old_pings();
