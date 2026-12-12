-- Same SQL as supabase/migrations/20261208120000_account_sync.sql.
-- The app can copy this file into the Supabase SQL editor.
-- Safe to run again. Auth users live in auth.users, which Supabase manages.

create table if not exists public.projects (
  user_id uuid not null references auth.users (id) on delete cascade,
  id text not null,
  document jsonb not null,
  updated_at timestamptz not null,
  primary key (user_id, id)
);

create table if not exists public.templates (
  user_id uuid not null references auth.users (id) on delete cascade,
  id text not null,
  template jsonb not null,
  updated_at timestamptz not null,
  primary key (user_id, id)
);

create table if not exists public.assets (
  user_id uuid not null references auth.users (id) on delete cascade,
  id text not null,
  content_type text not null,
  created_at timestamptz not null,
  primary key (user_id, id)
);

create table if not exists public.deletions (
  user_id uuid not null references auth.users (id) on delete cascade,
  entity text not null,
  id text not null,
  deleted_at timestamptz not null,
  primary key (user_id, entity, id)
);

create table if not exists public.preferences (
  user_id uuid primary key references auth.users (id) on delete cascade,
  settings jsonb not null,
  updated_at timestamptz not null
);

alter table public.projects enable row level security;
alter table public.templates enable row level security;
alter table public.assets enable row level security;
alter table public.deletions enable row level security;
alter table public.preferences enable row level security;

drop policy if exists projects_own on public.projects;
create policy projects_own on public.projects
  for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

drop policy if exists templates_own on public.templates;
create policy templates_own on public.templates
  for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

drop policy if exists assets_own on public.assets;
create policy assets_own on public.assets
  for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

drop policy if exists deletions_own on public.deletions;
create policy deletions_own on public.deletions
  for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

drop policy if exists preferences_own on public.preferences;
create policy preferences_own on public.preferences
  for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

grant select, insert, update, delete on public.projects, public.templates, public.assets, public.deletions, public.preferences to authenticated;

insert into storage.buckets (id, name, public)
values ('chameleon-assets', 'chameleon-assets', false)
on conflict (id) do nothing;

drop policy if exists chameleon_asset_read on storage.objects;
create policy chameleon_asset_read on storage.objects
  for select to authenticated
  using (
    bucket_id = 'chameleon-assets'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists chameleon_asset_insert on storage.objects;
create policy chameleon_asset_insert on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'chameleon-assets'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists chameleon_asset_update on storage.objects;
create policy chameleon_asset_update on storage.objects
  for update to authenticated
  using (
    bucket_id = 'chameleon-assets'
    and (storage.foldername(name))[1] = auth.uid()::text
  )
  with check (
    bucket_id = 'chameleon-assets'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists chameleon_asset_delete on storage.objects;
create policy chameleon_asset_delete on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'chameleon-assets'
    and (storage.foldername(name))[1] = auth.uid()::text
  );
