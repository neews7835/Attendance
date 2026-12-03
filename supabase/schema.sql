-- The Best Future School: attendance database
-- Paste this whole file into Supabase > SQL Editor > New query, then press Run.
-- It is safe to run more than once.
--
-- BEFORE YOU RUN: the starting admin PIN is 246810. Change it later inside the app
-- (Admin > Settings), or edit the number on the line marked "ADMIN PIN" below.

create extension if not exists pgcrypto with schema extensions;

-- ---------- Tables ----------
create table if not exists public.settings (
  key   text primary key,
  value text not null
);

create table if not exists public.classes (
  id         uuid primary key default gen_random_uuid(),
  name       text not null unique,
  teacher    text not null default '',
  wa_group   text not null default '',
  pin_hash   text,
  sort_order int  not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.students (
  id         uuid primary key default gen_random_uuid(),
  class_id   uuid not null references public.classes(id) on delete cascade,
  name       text not null,
  seq        bigserial,
  created_at timestamptz not null default now(),
  unique (class_id, name)
);

create table if not exists public.attendance (
  day        date not null,
  student_id uuid not null references public.students(id) on delete cascade,
  class_id   uuid not null references public.classes(id) on delete cascade,
  status     text not null check (status in ('p','a','l')),
  updated_at timestamptz not null default now(),
  primary key (day, student_id)
);

create table if not exists public.login_failures (
  id     bigserial primary key,
  bucket text not null,
  at     timestamptz not null default now()
);
create index if not exists login_failures_bucket_at on public.login_failures (bucket, at);

-- ---------- Lock the tables: nobody can read them directly ----------
alter table public.settings       enable row level security;
alter table public.classes        enable row level security;
alter table public.students       enable row level security;
alter table public.attendance     enable row level security;
alter table public.login_failures enable row level security;
revoke all on public.settings, public.classes, public.students, public.attendance, public.login_failures from anon, authenticated;

-- ---------- Starting data ----------
-- ADMIN PIN (change the number inside the quotes if you like)
insert into public.settings (key, value)
values ('admin_pin_hash', extensions.crypt('246810', extensions.gen_salt('bf')))
on conflict (key) do nothing;

insert into public.classes (name, sort_order) values
  ('Play Group', 1), ('Nursery', 2), ('Class 1', 3), ('Class 2', 4), ('Class 3', 5),
  ('Class 4', 6), ('Class 5', 7), ('Class 6', 8), ('Class 7', 9), ('Class 8', 10),
  ('Class 9', 11), ('Class 10', 12)
on conflict (name) do nothing;

-- ---------- Internal PIN checks (not callable from the app directly) ----------
create or replace function public._auth_admin(p_pin text) returns text
language plpgsql security definer set search_path = public, extensions as $$
begin
  if (select count(*) from login_failures where bucket = 'admin' and at > now() - interval '10 minutes') >= 10 then
    return 'Too many wrong attempts. Try again in 10 minutes.';
  end if;
  if p_pin is null or not exists (select 1 from settings where key = 'admin_pin_hash' and value = crypt(p_pin, value)) then
    insert into login_failures (bucket) values ('admin');
    return 'Wrong admin PIN.';
  end if;
  return null;
end $$;

create or replace function public._auth_class(p_class uuid, p_pin text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare h text;
begin
  select pin_hash into h from classes where id = p_class;
  if not found then return 'Class not found.'; end if;
  if h is null then return 'No PIN is set for this class yet. Ask the admin.'; end if;
  if (select count(*) from login_failures where bucket = p_class::text and at > now() - interval '10 minutes') >= 10 then
    return 'Too many wrong attempts. Try again in 10 minutes.';
  end if;
  if p_pin is null or h <> crypt(p_pin, h) then
    insert into login_failures (bucket) values (p_class::text);
    return 'Wrong class PIN.';
  end if;
  return null;
end $$;

-- ---------- Functions the app calls ----------
create or replace function public.public_classes() returns jsonb
language sql security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name) order by sort_order, name), '[]'::jsonb) from classes;
$$;

create or replace function public.admin_data(p_pin text, p_day date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select jsonb_build_object('ok', true, 'classes', coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id, 'name', c.name, 'teacher', c.teacher, 'wa_group', c.wa_group,
      'pin_set', c.pin_hash is not null,
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name) order by s.seq)
                            from students s where s.class_id = c.id), '[]'::jsonb),
      'marks', coalesce((select jsonb_object_agg(a.student_id::text, a.status)
                         from attendance a where a.class_id = c.id and a.day = p_day), '{}'::jsonb)
    ) order by c.sort_order, c.name), '[]'::jsonb))
  into res from classes c;
  return res;
end $$;

create or replace function public.admin_save_class(p_pin text, p_class uuid, p_teacher text, p_group text, p_new_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; t text := left(trim(coalesce(p_teacher, '')), 80); g text := left(trim(coalesce(p_group, '')), 300);
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if g <> '' and g !~* '^https://' then return jsonb_build_object('ok', false, 'error', 'Group link must start with https://'); end if;
  if coalesce(p_new_pin, '') <> '' and p_new_pin !~ '^[0-9]{4,8}$' then
    return jsonb_build_object('ok', false, 'error', 'PIN must be 4 to 8 digits.');
  end if;
  update classes set teacher = t, wa_group = g where id = p_class;
  if coalesce(p_new_pin, '') <> '' then
    update classes set pin_hash = crypt(p_new_pin, gen_salt('bf')) where id = p_class;
    delete from login_failures where bucket = p_class::text;
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_add_class(p_pin text, p_name text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; n text := left(trim(coalesce(p_name, '')), 60);
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if n = '' then return jsonb_build_object('ok', false, 'error', 'Enter a class name.'); end if;
  begin
    insert into classes (name, sort_order) values (n, coalesce((select max(sort_order) from classes), 0) + 1);
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'A class with this name already exists.');
  end;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_add_students(p_pin text, p_class uuid, p_names text[]) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; n text; added int := 0; c int;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if not exists (select 1 from classes where id = p_class) then return jsonb_build_object('ok', false, 'error', 'Class not found.'); end if;
  foreach n in array coalesce(p_names, '{}') loop
    n := left(trim(n), 80);
    if n <> '' then
      insert into students (class_id, name) values (p_class, n) on conflict (class_id, name) do nothing;
      get diagnostics c = row_count;
      added := added + c;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'added', added);
end $$;

create or replace function public.admin_delete_student(p_pin text, p_student uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  delete from students where id = p_student;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_set_pin(p_pin text, p_new text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if p_new is null or p_new !~ '^[0-9]{4,8}$' then return jsonb_build_object('ok', false, 'error', 'PIN must be 4 to 8 digits.'); end if;
  update settings set value = crypt(p_new, gen_salt('bf')) where key = 'admin_pin_hash';
  delete from login_failures where bucket = 'admin';
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.teacher_data(p_class uuid, p_pin text, p_day date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select jsonb_build_object('ok', true, 'id', c.id, 'name', c.name, 'teacher', c.teacher,
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name) order by s.seq)
                            from students s where s.class_id = c.id), '[]'::jsonb),
      'marks', coalesce((select jsonb_object_agg(a.student_id::text, a.status)
                         from attendance a where a.class_id = c.id and a.day = p_day), '{}'::jsonb))
  into res from classes c where c.id = p_class;
  return res;
end $$;

create or replace function public.teacher_mark(p_class uuid, p_pin text, p_day date, p_student uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if p_day < current_date - 30 or p_day > current_date + 1 then
    return jsonb_build_object('ok', false, 'error', 'This date is outside the allowed range.');
  end if;
  if not exists (select 1 from students where id = p_student and class_id = p_class) then
    return jsonb_build_object('ok', false, 'error', 'Student not found in this class.');
  end if;
  if coalesce(p_status, '') = '' then
    delete from attendance where day = p_day and student_id = p_student;
  elsif p_status in ('p', 'a', 'l') then
    insert into attendance (day, student_id, class_id, status) values (p_day, p_student, p_class, p_status)
    on conflict (day, student_id) do update set status = excluded.status, updated_at = now();
  else
    return jsonb_build_object('ok', false, 'error', 'Invalid status.');
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.teacher_mark_all_present(p_class uuid, p_pin text, p_day date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if p_day < current_date - 30 or p_day > current_date + 1 then
    return jsonb_build_object('ok', false, 'error', 'This date is outside the allowed range.');
  end if;
  insert into attendance (day, student_id, class_id, status)
  select p_day, s.id, p_class, 'p' from students s where s.class_id = p_class
  on conflict (day, student_id) do nothing;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Permissions: the app may call only these functions ----------
revoke all on function public._auth_admin(text) from public, anon, authenticated;
revoke all on function public._auth_class(uuid, text) from public, anon, authenticated;

revoke all on function public.public_classes() from public;
revoke all on function public.admin_data(text, date) from public;
revoke all on function public.admin_save_class(text, uuid, text, text, text) from public;
revoke all on function public.admin_add_class(text, text) from public;
revoke all on function public.admin_add_students(text, uuid, text[]) from public;
revoke all on function public.admin_delete_student(text, uuid) from public;
revoke all on function public.admin_set_pin(text, text) from public;
revoke all on function public.teacher_data(uuid, text, date) from public;
revoke all on function public.teacher_mark(uuid, text, date, uuid, text) from public;
revoke all on function public.teacher_mark_all_present(uuid, text, date) from public;

grant execute on function public.public_classes() to anon, authenticated;
grant execute on function public.admin_data(text, date) to anon, authenticated;
grant execute on function public.admin_save_class(text, uuid, text, text, text) to anon, authenticated;
grant execute on function public.admin_add_class(text, text) to anon, authenticated;
grant execute on function public.admin_add_students(text, uuid, text[]) to anon, authenticated;
grant execute on function public.admin_delete_student(text, uuid) to anon, authenticated;
grant execute on function public.admin_set_pin(text, text) to anon, authenticated;
grant execute on function public.teacher_data(uuid, text, date) to anon, authenticated;
grant execute on function public.teacher_mark(uuid, text, date, uuid, text) to anon, authenticated;
grant execute on function public.teacher_mark_all_present(uuid, text, date) to anon, authenticated;
