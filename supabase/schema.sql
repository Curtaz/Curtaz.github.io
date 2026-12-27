-- Run in a new Supabase project's SQL Editor. Enable Anonymous Sign-Ins in Auth.
-- Invite creation is done separately in the SQL Editor; never commit the code.
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.group_members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 32),
  joined_at timestamptz not null default now()
);

create table if not exists public.invite_tokens (
  code_hash text primary key,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.invite_attempts (
  user_id uuid not null references auth.users(id) on delete cascade,
  attempted_at timestamptz not null default now()
);
create index if not exists invite_attempts_user_time on public.invite_attempts(user_id, attempted_at);

create table if not exists public.photos (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.group_members(user_id),
  storage_path text not null unique,
  created_at timestamptz not null default now()
);
create table if not exists public.photo_answers (
  photo_id uuid primary key references public.photos(id) on delete cascade,
  latitude double precision not null check (latitude between -90 and 90),
  longitude double precision not null check (longitude between -180 and 180),
  taken_on date not null check (taken_on between date '1900-01-01' and current_date)
);

alter table public.group_members enable row level security;
alter table public.invite_tokens enable row level security;
alter table public.invite_attempts enable row level security;
alter table public.photos enable row level security;
alter table public.photo_answers enable row level security;

revoke all on public.invite_tokens, public.invite_attempts, public.photo_answers from anon, authenticated;
revoke all on public.group_members, public.photos from anon, authenticated;
grant select on public.group_members, public.photos to authenticated;

create policy "member sees their own account" on public.group_members
  for select to authenticated using (user_id = (select auth.uid()));
create policy "members see shared photos" on public.photos
  for select to authenticated
  using (exists (select 1 from public.group_members m where m.user_id = (select auth.uid())));

insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values ('game-photos', 'game-photos', false, 2097152, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = 2097152,
  allowed_mime_types = array['image/jpeg'];

create policy "member uploads only into their folder" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'game-photos'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and exists (select 1 from public.group_members m where m.user_id = (select auth.uid())));

create policy "member reads submitted photos" on storage.objects
  for select to authenticated
  using (bucket_id = 'game-photos'
    and exists (select 1 from public.group_members m where m.user_id = (select auth.uid()))
    and exists (select 1 from public.photos p where p.storage_path = name));

create or replace function public.join_group(p_code text, p_name text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_name text := trim(p_name);
begin
  if v_uid is null or char_length(v_name) not between 1 and 32 then
    raise exception 'Nome non valido';
  end if;
  if exists (select 1 from public.group_members where user_id = v_uid) then
    return true;
  end if;
  if (select count(*) from public.invite_attempts
      where user_id = v_uid and attempted_at > now() - interval '15 minutes') >= 8 then
    raise exception 'Troppi tentativi: riprova fra 15 minuti';
  end if;
  insert into public.invite_attempts(user_id) values (v_uid);
  if not exists (
    select 1 from public.invite_tokens
    where code_hash = encode(extensions.digest(convert_to(trim(p_code), 'UTF8'), 'sha256'), 'hex')
      and active
  ) then return false; end if;
  insert into public.group_members(user_id, display_name) values(v_uid, v_name)
    on conflict (user_id) do nothing;
  return true;
end $$;

create or replace function public.publish_photo(p_path text, p_lat double precision,
  p_lon double precision, p_date date)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_id uuid;
begin
  if v_uid is null or not exists (select 1 from public.group_members where user_id = v_uid)
    or p_path !~ ('^' || v_uid::text || '/[0-9a-f-]{36}\.jpg$')
    or p_lat is null or p_lat not between -90 and 90
    or p_lon is null or p_lon not between -180 and 180
    or p_date is null or p_date not between date '1900-01-01' and current_date
    or not exists (select 1 from storage.objects where bucket_id = 'game-photos' and name = p_path)
  then raise exception 'Foto o risposta non valida'; end if;
  insert into public.photos(owner, storage_path) values(v_uid, p_path) returning id into v_id;
  insert into public.photo_answers(photo_id, latitude, longitude, taken_on)
    values(v_id, p_lat, p_lon, p_date);
  return v_id;
end $$;

create or replace function public.get_game_photos()
returns table (id uuid, owner uuid, storage_path text, created_at timestamptz)
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists
    (select 1 from public.group_members where user_id = auth.uid())
  then raise exception 'Accesso non autorizzato'; end if;
  return query select p.id, p.owner, p.storage_path, p.created_at
    from public.photos p where p.owner <> auth.uid()
    order by random() limit 10;
end $$;

create or replace function public.submit_guess(p_photo_id uuid, p_lat double precision,
  p_lon double precision, p_year integer, p_month integer)
returns table (latitude double precision, longitude double precision, taken_on date,
  distance_km double precision, location_points integer, month_difference integer, time_points integer)
language plpgsql security definer set search_path = '' as $$
declare a public.photo_answers%rowtype; v_h double precision; v_months integer;
begin
  if auth.uid() is null or not exists
    (select 1 from public.group_members where user_id = auth.uid())
    or p_lat is null or p_lat not between -90 and 90
    or p_lon is null or p_lon not between -180 and 180
    or p_year is null or p_year not between 1900 and extract(year from current_date)::integer
    or p_month is null or p_month not between 1 and 12
  then raise exception 'Risposta non valida'; end if;
  select ans.* into a from public.photo_answers ans
    join public.photos p on p.id = ans.photo_id where p.id = p_photo_id;
  if not found then raise exception 'Foto non trovata'; end if;
  v_h := power(sin(radians(a.latitude - p_lat) / 2), 2)
    + cos(radians(p_lat)) * cos(radians(a.latitude))
    * power(sin(radians(a.longitude - p_lon) / 2), 2);
  v_months := abs((p_year * 12 + p_month) -
    (extract(year from a.taken_on)::integer * 12 + extract(month from a.taken_on)::integer));
  return query select a.latitude, a.longitude, a.taken_on,
    2 * 6371 * asin(sqrt(least(1.0, greatest(0.0, v_h)))),
    round(5000 * exp(-(2 * 6371 * asin(sqrt(least(1.0, greatest(0.0, v_h))))) / 1500))::integer,
    v_months, round(5000 * exp(-v_months::double precision / 36))::integer;
end $$;

revoke all on function public.join_group(text, text),
  public.publish_photo(text, double precision, double precision, date),
  public.get_game_photos(),
  public.submit_guess(uuid, double precision, double precision, integer, integer)
  from public, anon;
grant execute on function public.join_group(text, text),
  public.publish_photo(text, double precision, double precision, date),
  public.get_game_photos(),
  public.submit_guess(uuid, double precision, double precision, integer, integer)
  to authenticated;

-- In the SQL Editor, create a random code and insert ONLY its hash:
-- select encode(extensions.gen_random_bytes(18), 'hex') as invite_code;
-- insert into public.invite_tokens(code_hash)
-- values (encode(extensions.digest(convert_to('PASTE_CODE_HERE', 'UTF8'), 'sha256'), 'hex'));
