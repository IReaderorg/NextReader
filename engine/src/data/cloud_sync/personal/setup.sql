-- For a NEW personal Supabase project. Stop if the table already exists.
-- Create an Auth user in the Supabase dashboard, then sign in on each device.
begin;
create table public.sync_manifest (
    user_id text primary key,
    manifest jsonb not null check (jsonb_typeof(manifest) = 'object'),
    updated_at bigint not null check (updated_at >= 0)
);
alter table public.sync_manifest enable row level security;
revoke all on table public.sync_manifest from public, anon, authenticated;
grant select, insert, update on table public.sync_manifest to authenticated;
create policy read_own_manifest on public.sync_manifest for select to authenticated
    using (user_id = (select auth.uid())::text);
create policy insert_own_manifest on public.sync_manifest for insert to authenticated
    with check (user_id = (select auth.uid())::text);
create policy update_own_manifest on public.sync_manifest for update to authenticated
    using (user_id = (select auth.uid())::text)
    with check (user_id = (select auth.uid())::text);
commit;
