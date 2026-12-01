-- Unmute: private rooms, invitations, and profile photos.
-- Run this once in Supabase SQL Editor. Existing message policies are replaced
-- so a permissive legacy policy cannot accidentally expose private-room messages.

create table if not exists public.chat_rooms (
  slug text primary key check (slug ~ '^[a-z0-9][a-z0-9-]{0,39}$'),
  name text not null check (char_length(name) between 1 and 40),
  is_public boolean not null default false,
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.room_members (
  room_slug text not null references public.chat_rooms(slug) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (room_slug, user_id)
);

create table if not exists public.room_invites (
  id uuid primary key default gen_random_uuid(),
  room_slug text not null references public.chat_rooms(slug) on delete cascade,
  email text not null,
  invited_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (room_slug, email)
);

alter table public.messages add column if not exists author_avatar_url text;

-- Preserve the existing default channels and all legacy room names as public.
insert into public.chat_rooms (slug, name, is_public, created_by)
select room, room, true, (select id from auth.users order by created_at limit 1)
from (select distinct room from public.messages where room ~ '^[a-z0-9][a-z0-9-]{0,39}$') legacy
where exists (select 1 from auth.users)
on conflict (slug) do nothing;

-- Seed built-in rooms for a fresh database. Existing installations have users;
-- the inserted creator is only a placeholder owner for these public rooms.
insert into public.chat_rooms (slug, name, is_public, created_by)
select defaults.slug, defaults.name, true, u.id
from (values ('general','general'), ('random','random'), ('help','help')) as defaults(slug,name)
cross join lateral (select id from auth.users order by created_at limit 1) u
on conflict (slug) do nothing;

create or replace function public.can_join_room(target_slug text)
returns boolean language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.chat_rooms r
    where r.slug = target_slug and r.created_by = auth.uid()
  ) or exists (
    select 1 from public.room_invites i
    where i.room_slug = target_slug
      and lower(i.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;

create or replace function public.can_access_room(target_slug text)
returns boolean language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.chat_rooms r
    where r.slug = target_slug and (
      r.is_public or r.created_by = auth.uid() or exists (
        select 1 from public.room_members m
        where m.room_slug = r.slug and m.user_id = auth.uid()
      )
    )
  );
$$;

alter table public.chat_rooms enable row level security;
alter table public.room_members enable row level security;
alter table public.room_invites enable row level security;
alter table public.messages enable row level security;

drop policy if exists "Rooms visible to members" on public.chat_rooms;
drop policy if exists "Users create rooms" on public.chat_rooms;
drop policy if exists "Owners delete rooms" on public.chat_rooms;
create policy "Rooms visible to members" on public.chat_rooms for select to authenticated
using (is_public or created_by = auth.uid() or exists (
  select 1 from public.room_members m where m.room_slug = slug and m.user_id = auth.uid()
));
create policy "Users create rooms" on public.chat_rooms for insert to authenticated
with check (created_by = auth.uid() and is_public = false);
create policy "Owners delete rooms" on public.chat_rooms for delete to authenticated
using (created_by = auth.uid());

drop policy if exists "Members see own or owned room memberships" on public.room_members;
drop policy if exists "Users join invited rooms" on public.room_members;
create policy "Members see own or owned room memberships" on public.room_members for select to authenticated
using (user_id = auth.uid() or exists (
  select 1 from public.chat_rooms r where r.slug = room_slug and r.created_by = auth.uid()
));
create policy "Users join invited rooms" on public.room_members for insert to authenticated
with check (user_id = auth.uid() and public.can_join_room(room_slug));

drop policy if exists "Invitees and owners view room invites" on public.room_invites;
drop policy if exists "Room owners invite people" on public.room_invites;
drop policy if exists "Invitees or owners remove invites" on public.room_invites;
create policy "Invitees and owners view room invites" on public.room_invites for select to authenticated
using (lower(email) = lower(coalesce(auth.jwt() ->> 'email', '')) or invited_by = auth.uid());
create policy "Room owners invite people" on public.room_invites for insert to authenticated
with check (invited_by = auth.uid() and exists (
  select 1 from public.chat_rooms r where r.slug = room_slug and r.created_by = auth.uid()
) and lower(email) <> lower(coalesce(auth.jwt() ->> 'email', '')));
create policy "Invitees or owners remove invites" on public.room_invites for delete to authenticated
using (lower(email) = lower(coalesce(auth.jwt() ->> 'email', '')) or invited_by = auth.uid());

-- Remove legacy message policies before adding membership enforcement.
do $$ declare p record; begin
  for p in select policyname from pg_policies where schemaname = 'public' and tablename = 'messages'
  loop execute format('drop policy if exists %I on public.messages', p.policyname); end loop;
end $$;
create policy "Room members read messages" on public.messages for select to authenticated
using (public.can_access_room(room));
create policy "Room members send messages" on public.messages for insert to authenticated
with check (user_id = auth.uid() and public.can_access_room(room));
create policy "Authors update their messages" on public.messages for update to authenticated
using (user_id = auth.uid() and public.can_access_room(room))
with check (user_id = auth.uid() and public.can_access_room(room));
create policy "Authors delete their messages" on public.messages for delete to authenticated
using (user_id = auth.uid() and public.can_access_room(room));

-- Profile images are uploaded to a private bucket; the app displays signed URLs.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('profile-photos', 'profile-photos', false, 2097152, array['image/jpeg','image/png','image/webp','image/gif'])
on conflict (id) do update set public = false, file_size_limit = 2097152,
  allowed_mime_types = array['image/jpeg','image/png','image/webp','image/gif'];
drop policy if exists "Users manage own profile photos" on storage.objects;
create policy "Users manage own profile photos" on storage.objects for all to authenticated
using (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = auth.uid()::text)
with check (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = auth.uid()::text);
