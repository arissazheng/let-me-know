-- Let Me Know v3 - upvotes on incident reports, and a comment section (with upvotes) per report.
-- Run once in the Supabase dashboard: SQL Editor -> New query -> paste -> Run.
--
-- Like reports, comments are anonymous to other students: they see the text, when it was
-- posted, and its upvotes, never who wrote or voted. Students only see and join discussions
-- of their own campus's reports, because every check below goes through the reports table's
-- own campus rule.

-- --- Upvotes on reports -----------------------------------------------------
create table if not exists public.report_votes (
  report_id  uuid not null references public.reports (id) on delete cascade,
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (report_id, user_id)
);
alter table public.report_votes enable row level security;
drop policy if exists "students see their own votes" on public.report_votes;
create policy "students see their own votes" on public.report_votes
  for select to authenticated using (user_id = auth.uid());
drop policy if exists "students vote on their campus's reports" on public.report_votes;
create policy "students vote on their campus's reports" on public.report_votes
  for insert to authenticated
  with check (user_id = auth.uid() and exists (select 1 from public.reports r where r.id = report_id));
drop policy if exists "students take back their votes" on public.report_votes;
create policy "students take back their votes" on public.report_votes
  for delete to authenticated using (user_id = auth.uid());
grant select, delete on public.report_votes to authenticated;
grant insert (report_id) on public.report_votes to authenticated;

-- --- Comments ---------------------------------------------------------------
create table if not exists public.report_comments (
  id         uuid primary key default gen_random_uuid(),
  report_id  uuid not null references public.reports (id) on delete cascade,
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  body       text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now()
);
create index if not exists report_comments_report on public.report_comments (report_id, created_at);
alter table public.report_comments enable row level security;
drop policy if exists "students comment on their campus's reports" on public.report_comments;
create policy "students comment on their campus's reports" on public.report_comments
  for insert to authenticated
  with check (user_id = auth.uid() and exists (select 1 from public.reports r where r.id = report_id));
drop policy if exists "students delete their own comments" on public.report_comments;
create policy "students delete their own comments" on public.report_comments
  for delete to authenticated using (user_id = auth.uid());
drop policy if exists "students see their own comments" on public.report_comments;
create policy "students see their own comments" on public.report_comments
  for select to authenticated using (user_id = auth.uid());
grant select, delete on public.report_comments to authenticated;
grant insert (id, report_id, body) on public.report_comments to authenticated;

create table if not exists public.comment_votes (
  comment_id uuid not null references public.report_comments (id) on delete cascade,
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id)
);
alter table public.comment_votes enable row level security;
drop policy if exists "students see their own comment votes" on public.comment_votes;
create policy "students see their own comment votes" on public.comment_votes
  for select to authenticated using (user_id = auth.uid());
drop policy if exists "students vote on comments" on public.comment_votes;
create policy "students vote on comments" on public.comment_votes
  for insert to authenticated
  with check (user_id = auth.uid() and exists (
    select 1 from public.report_comments c join public.reports r on r.id = c.report_id
    where c.id = comment_id and r.campus = public.my_campus()));
drop policy if exists "students take back comment votes" on public.comment_votes;
create policy "students take back comment votes" on public.comment_votes
  for delete to authenticated using (user_id = auth.uid());
grant select, delete on public.comment_votes to authenticated;
grant insert (comment_id) on public.comment_votes to authenticated;

-- --- What the apps read -----------------------------------------------------
-- Upvotes for a set of reports, and whether the student upvoted each.
create or replace function public.report_vote_counts(ids uuid[])
returns table (report_id uuid, votes bigint, voted boolean)
language sql stable security definer set search_path = public
as $$
  select r.id,
         (select count(*) from public.report_votes v where v.report_id = r.id),
         exists (select 1 from public.report_votes v where v.report_id = r.id and v.user_id = auth.uid())
  from public.reports r
  where r.id = any(ids) and r.campus = public.my_campus()
$$;
revoke all on function public.report_vote_counts(uuid[]) from public, anon;
grant execute on function public.report_vote_counts(uuid[]) to authenticated;

-- A report's comments, most upvoted first, then oldest first; no author, only whether it's yours.
create or replace function public.report_discussion(report uuid)
returns table (id uuid, body text, created_at timestamptz, votes bigint, voted boolean, mine boolean)
language sql stable security definer set search_path = public
as $$
  select c.id, c.body, c.created_at,
         (select count(*) from public.comment_votes v where v.comment_id = c.id) as votes,
         exists (select 1 from public.comment_votes v where v.comment_id = c.id and v.user_id = auth.uid()),
         c.user_id = auth.uid()
  from public.report_comments c
  join public.reports r on r.id = c.report_id
  where c.report_id = report and r.campus = public.my_campus()
  order by votes desc, c.created_at
$$;
revoke all on function public.report_discussion(uuid) from public, anon;
grant execute on function public.report_discussion(uuid) to authenticated;
