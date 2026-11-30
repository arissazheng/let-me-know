-- Let Me Know v3 - travel modes on shared trips, and each campus's own streetlights.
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
