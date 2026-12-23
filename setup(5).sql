-- Baichogram: основная схема Supabase
-- Выполнять в SQL Editor проекта Supabase один раз.

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 30),
  mood text check (char_length(mood) <= 80),
  music text check (char_length(music) <= 100),
  about text check (char_length(about) <= 500),
  avatar text
);

create table if not exists public.links (
  owner uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  target uuid not null references public.profiles(id) on delete cascade,
  top boolean not null default false,
  rel text,
  primary key(owner,target),
  check(owner <> target)
);

create table if not exists public.posts (
  id bigint generated always as identity primary key,
  uid uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  body text check (char_length(body) <= 600),
  file text,
  kind text check (kind is null or kind in ('image','video','audio')),
  round boolean not null default false,
  created_at timestamptz not null default now(),
  check (coalesce(char_length(body),0) > 0 or file is not null)
);

create table if not exists public.auras (
  post bigint not null references public.posts(id) on delete cascade,
  uid uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  primary key(post,uid)
);

create table if not exists public.comments (
  id bigint generated always as identity primary key,
  post bigint not null references public.posts(id) on delete cascade,
  uid uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  body text not null check (char_length(body) between 1 and 300),
  created_at timestamptz not null default now()
);

-- Миграция для уже существующей таблицы comments из ранней версии.
alter table public.comments add column if not exists created_at timestamptz not null default now();

create index if not exists posts_created_at_idx on public.posts(created_at desc);
create index if not exists posts_uid_idx on public.posts(uid);
create index if not exists comments_post_idx on public.comments(post,id);
create index if not exists links_owner_idx on public.links(owner);
create index if not exists auras_post_idx on public.auras(post);

alter table public.profiles enable row level security;
alter table public.links enable row level security;
alter table public.posts enable row level security;
alter table public.auras enable row level security;
alter table public.comments enable row level security;

-- Удаляем политики из предыдущей версии, чтобы они не расширяли доступ неожиданно.
drop policy if exists r on public.profiles;
drop policy if exists w on public.profiles;
drop policy if exists r on public.links;
drop policy if exists w on public.links;
drop policy if exists r on public.posts;
drop policy if exists w on public.posts;
drop policy if exists r on public.auras;
drop policy if exists w on public.auras;
drop policy if exists r on public.comments;
drop policy if exists w on public.comments;

drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (true);
drop policy if exists profiles_insert_own on public.profiles;
create policy profiles_insert_own on public.profiles for insert to authenticated with check (id = auth.uid());
drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists links_read_own on public.links;
create policy links_read_own on public.links for select to authenticated using (owner = auth.uid());
drop policy if exists links_write_own on public.links;
create policy links_write_own on public.links for all to authenticated using (owner = auth.uid()) with check (owner = auth.uid());

drop policy if exists posts_read on public.posts;
create policy posts_read on public.posts for select to authenticated using (true);
drop policy if exists posts_insert_own on public.posts;
create policy posts_insert_own on public.posts for insert to authenticated with check (uid = auth.uid());
drop policy if exists posts_update_own on public.posts;
create policy posts_update_own on public.posts for update to authenticated using (uid = auth.uid()) with check (uid = auth.uid());
drop policy if exists posts_delete_own on public.posts;
create policy posts_delete_own on public.posts for delete to authenticated using (uid = auth.uid());

drop policy if exists auras_read on public.auras;
create policy auras_read on public.auras for select to authenticated using (true);
drop policy if exists auras_write_own on public.auras;
create policy auras_write_own on public.auras for all to authenticated using (uid = auth.uid()) with check (uid = auth.uid());

drop policy if exists comments_read on public.comments;
create policy comments_read on public.comments for select to authenticated using (true);
drop policy if exists comments_insert_own on public.comments;
create policy comments_insert_own on public.comments for insert to authenticated with check (uid = auth.uid());
drop policy if exists comments_delete_own on public.comments;
create policy comments_delete_own on public.comments for delete to authenticated using (uid = auth.uid());
drop policy if exists comments_update_own on public.comments;
create policy comments_update_own on public.comments for update to authenticated using (uid = auth.uid()) with check (uid = auth.uid());

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values (
  'media','media',true,33554432,
  array['image/jpeg','image/png','image/webp','image/gif','video/mp4','video/webm','audio/mpeg','audio/mp3','audio/ogg','audio/wav','audio/mp4']
)
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists media_upload_own_folder on storage.objects;
create policy media_upload_own_folder on storage.objects for insert to authenticated
with check (bucket_id = 'media' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists media_delete_own_folder on storage.objects;
create policy media_delete_own_folder on storage.objects for delete to authenticated
using (bucket_id = 'media' and (storage.foldername(name))[1] = auth.uid()::text);


-- Миграции для существующих установок (безопасно выполнять повторно).
alter table public.posts add column if not exists created_at timestamptz not null default now();
alter table public.comments add column if not exists created_at timestamptz not null default now();
alter table public.auras add column if not exists created_at timestamptz not null default now();

create index if not exists posts_created_at_idx on public.posts(created_at desc);
create index if not exists posts_uid_idx on public.posts(uid);
create index if not exists comments_post_idx on public.comments(post,id);
create index if not exists auras_post_idx on public.auras(post,created_at desc);
create index if not exists links_owner_idx on public.links(owner);

-- Подключаем таблицы к Realtime только если они ещё не опубликованы.
do $$
declare
  table_name text;
begin
  foreach table_name in array array['posts','comments','auras','profiles'] loop
    if not exists (
      select 1
      from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = table_name
    ) then
      execute format('alter publication supabase_realtime add table public.%I', table_name);
    end if;
  end loop;
end $$;
