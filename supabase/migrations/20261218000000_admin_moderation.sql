create table if not exists public.unmute_user_roles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('admin', 'mod')),
  created_at timestamptz not null default now()
);

create table if not exists public.unmute_power_states (
  user_id uuid primary key references auth.users(id) on delete cascade,
  enabled boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.unmute_censored_words (
  word text primary key,
  created_at timestamptz not null default now()
);

insert into public.unmute_censored_words (word)
values ('bastard'), ('bitch'), ('fuck'), ('shit')
on conflict (word) do nothing;

alter table public.unmute_user_roles enable row level security;
alter table public.unmute_power_states enable row level security;
alter table public.unmute_censored_words enable row level security;

revoke all on public.unmute_user_roles from public, anon, authenticated;
revoke all on public.unmute_power_states from public, anon, authenticated;
revoke all on public.unmute_censored_words from public, anon, authenticated;

create or replace function public.unmute_get_my_role()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select role
  from public.unmute_user_roles
  where user_id = auth.uid()
$$;

create or replace function public.unmute_get_user_roles()
returns table (user_id uuid, role text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in is required.';
  end if;

  return query
  select roles.user_id, roles.role
  from public.unmute_user_roles as roles;
end;
$$;

create or replace function public.unmute_get_power_mode()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select state.enabled
    from public.unmute_power_states as state
    where state.user_id = auth.uid()
  ), false)
$$;

create or replace function public.unmute_set_power_mode(p_enabled boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in is required.';
  end if;
  if p_enabled and not exists (
    select 1
    from public.unmute_user_roles
    where user_id = auth.uid()
  ) then
    raise exception 'You do not have moderation powers.';
  end if;

  insert into public.unmute_power_states (user_id, enabled, updated_at)
  values (auth.uid(), p_enabled, now())
  on conflict (user_id) do update
  set enabled = excluded.enabled, updated_at = excluded.updated_at;
  return p_enabled;
end;
$$;

create or replace function public.unmute_set_user_role(p_user_id uuid, p_role text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_target_role text;
begin
  if auth.uid() is null
    or not exists (
      select 1
      from public.unmute_user_roles as roles
      join public.unmute_power_states as state on state.user_id = roles.user_id
      where roles.user_id = auth.uid()
        and roles.role = 'admin'
        and state.enabled
    ) then
    raise exception 'Admin powers must be enabled.';
  end if;
  if p_user_id is null or p_user_id = auth.uid() then
    raise exception 'Choose another group member.';
  end if;
  if p_role is null or p_role not in ('admin', 'mod', 'none') then
    raise exception 'Choose admin, mod, or none.';
  end if;

  select role into current_target_role
  from public.unmute_user_roles
  where user_id = p_user_id;

  if current_target_role = 'admin' and p_role <> 'admin' then
    raise exception 'An admin cannot be changed through member controls.';
  end if;

  if p_role = 'none' then
    if current_target_role is distinct from 'mod' then
      raise exception 'Only mod powers can be removed.';
    end if;
    delete from public.unmute_user_roles where user_id = p_user_id;
    delete from public.unmute_power_states where user_id = p_user_id;
    return 'none';
  end if;

  insert into public.unmute_user_roles (user_id, role)
  values (p_user_id, p_role)
  on conflict (user_id) do update set role = excluded.role;

  return p_role;
end;
$$;

create or replace function public.unmute_get_censored_words()
returns table (word text)
language sql
stable
security definer
set search_path = ''
as $$
  select words.word
  from public.unmute_censored_words as words
  order by words.word
$$;

create or replace function public.unmute_replace_censored_words(p_words text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_word text;
  saved_count integer;
begin
  if auth.uid() is null
    or not exists (
      select 1
      from public.unmute_user_roles as roles
      join public.unmute_power_states as state on state.user_id = roles.user_id
      where roles.user_id = auth.uid()
        and roles.role = 'admin'
        and state.enabled
    ) then
    raise exception 'Admin powers must be enabled.';
  end if;
  if coalesce(cardinality(p_words), 0) > 100 then
    raise exception 'You can censor up to 100 words.';
  end if;

  delete from public.unmute_censored_words;
  foreach normalized_word in array coalesce(p_words, array[]::text[]) loop
    normalized_word := lower(btrim(normalized_word));
    if normalized_word !~ '^[a-z0-9_''-]{1,40}$' then
      raise exception 'Each entry must be a word of 1 to 40 letters, numbers, underscores, apostrophes, or hyphens.';
    end if;
    insert into public.unmute_censored_words (word)
    values (normalized_word)
    on conflict (word) do nothing;
  end loop;

  select count(*) into saved_count from public.unmute_censored_words;
  return saved_count;
end;
$$;

create or replace function public.unmute_update_room_name(p_room_slug text, p_name text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  room_owner uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in is required.';
  end if;
  select created_by into room_owner
  from public.chat_rooms
  where slug = p_room_slug
  for update;
  if not found then
    raise exception 'Group not found.';
  end if;
  if room_owner is distinct from auth.uid()
    and not exists (
      select 1
      from public.unmute_user_roles as roles
      join public.unmute_power_states as state on state.user_id = roles.user_id
      where roles.user_id = auth.uid()
        and roles.role in ('admin', 'mod')
        and state.enabled
    ) then
    raise exception 'Mod or admin powers must be enabled.';
  end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 40 then
    raise exception 'Group names must be between 1 and 40 characters.';
  end if;

  update public.chat_rooms
  set name = btrim(p_name)
  where slug = p_room_slug;
end;
$$;

create or replace function public.unmute_update_room_photo(p_room_slug text, p_avatar_url text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  room_owner uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in is required.';
  end if;
  select created_by into room_owner
  from public.chat_rooms
  where slug = p_room_slug
  for update;
  if not found then
    raise exception 'Group not found.';
  end if;
  if room_owner is distinct from auth.uid()
    and not exists (
      select 1
      from public.unmute_user_roles as roles
      join public.unmute_power_states as state on state.user_id = roles.user_id
      where roles.user_id = auth.uid()
        and roles.role in ('admin', 'mod')
        and state.enabled
    ) then
    raise exception 'Mod or admin powers must be enabled.';
  end if;
  if p_avatar_url is null
    or char_length(p_avatar_url) > 2048
    or p_avatar_url !~ '^https://apisxesvbvtncelgjqtp\.supabase\.co/storage/v1/object/public/chat-attachments/' then
    raise exception 'Choose a valid group photo.';
  end if;

  update public.chat_rooms
  set avatar_path = p_avatar_url
  where slug = p_room_slug;
end;
$$;

create or replace function public.unmute_delete_message(p_message_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  message_owner uuid;
  deleted_count integer;
begin
  if auth.uid() is null then
    raise exception 'Sign in is required.';
  end if;
  select user_id into message_owner
  from public.messages
  where id = p_message_id;
  if not found then
    return false;
  end if;
  if message_owner is distinct from auth.uid()
    and not exists (
      select 1
      from public.unmute_user_roles as roles
      join public.unmute_power_states as state on state.user_id = roles.user_id
      where roles.user_id = auth.uid()
        and roles.role = 'admin'
        and state.enabled
    ) then
    raise exception 'Admin powers must be enabled to delete another person''s message.';
  end if;

  delete from public.messages where id = p_message_id;
  get diagnostics deleted_count = row_count;
  return deleted_count > 0;
end;
$$;

revoke all on function public.unmute_get_my_role() from public, anon;
revoke all on function public.unmute_get_user_roles() from public, anon;
revoke all on function public.unmute_get_power_mode() from public, anon;
revoke all on function public.unmute_set_power_mode(boolean) from public, anon;
revoke all on function public.unmute_set_user_role(uuid, text) from public, anon;
revoke all on function public.unmute_get_censored_words() from public, anon;
revoke all on function public.unmute_replace_censored_words(text[]) from public, anon;
revoke all on function public.unmute_update_room_name(text, text) from public, anon;
revoke all on function public.unmute_update_room_photo(text, text) from public, anon;
revoke all on function public.unmute_delete_message(uuid) from public, anon;

grant execute on function public.unmute_get_my_role() to authenticated;
grant execute on function public.unmute_get_user_roles() to authenticated;
grant execute on function public.unmute_get_power_mode() to authenticated;
grant execute on function public.unmute_set_power_mode(boolean) to authenticated;
grant execute on function public.unmute_set_user_role(uuid, text) to authenticated;
grant execute on function public.unmute_get_censored_words() to authenticated;
grant execute on function public.unmute_replace_censored_words(text[]) to authenticated;
grant execute on function public.unmute_update_room_name(text, text) to authenticated;
grant execute on function public.unmute_update_room_photo(text, text) to authenticated;
grant execute on function public.unmute_delete_message(uuid) to authenticated;
