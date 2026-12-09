-- The Best Future School: update 2
-- Adds a roll number for every student. Students are listed by roll number.
-- Run this AFTER update-1.sql. Safe to run more than once. Existing data is kept.

alter table public.students add column if not exists roll text not null default '';

create or replace function public.teacher_data(p_class uuid, p_pin text, p_day date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select jsonb_build_object('ok', true, 'id', c.id, 'name', c.name, 'teacher', c.teacher,
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'roll', s.roll) order by (case when s.roll ~ '^[0-9]+$' then s.roll::int end) nulls last, s.seq)
                            from students s where s.class_id = c.id), '[]'::jsonb),
      'marks', coalesce((select jsonb_object_agg(a.student_id::text, a.status)
                         from attendance a where a.class_id = c.id and a.day = p_day), '{}'::jsonb))
  into res from classes c where c.id = p_class;
  return res;
end $$;

create or replace function public.admin_data(p_pin text, p_day date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select jsonb_build_object('ok', true, 'classes', coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id, 'name', c.name, 'teacher', c.teacher, 'wa_group', c.wa_group, 'fee', c.default_fee,
      'pin_set', c.pin_hash is not null,
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'roll', s.roll,
                              'parent_name', s.parent_name, 'parent_phone', s.parent_phone, 'fee', s.monthly_fee) order by (case when s.roll ~ '^[0-9]+$' then s.roll::int end) nulls last, s.seq)
                            from students s where s.class_id = c.id), '[]'::jsonb),
      'marks', coalesce((select jsonb_object_agg(a.student_id::text, a.status)
                         from attendance a where a.class_id = c.id and a.day = p_day), '{}'::jsonb)
    ) order by c.sort_order, c.name), '[]'::jsonb))
  into res from classes c;
  return res;
end $$;

create or replace function public.admin_fees(p_pin text, p_month text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then return jsonb_build_object('ok', false, 'error', 'Invalid month.'); end if;
  select jsonb_build_object('ok', true, 'classes', coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id, 'name', c.name,
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'roll', s.roll,
                              'parent_name', s.parent_name, 'parent_phone', s.parent_phone, 'fee', s.monthly_fee,
                              'due', coalesce(f.due, s.monthly_fee), 'paid', coalesce(f.paid, 0)) order by (case when s.roll ~ '^[0-9]+$' then s.roll::int end) nulls last, s.seq)
                            from students s left join fees f on f.student_id = s.id and f.month = p_month
                            where s.class_id = c.id), '[]'::jsonb)
    ) order by c.sort_order, c.name), '[]'::jsonb))
  into res from classes c;
  return res;
end $$;

create or replace function public.admin_month_report(p_pin text, p_month text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb; m0 date; m1 date;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then return jsonb_build_object('ok', false, 'error', 'Invalid month.'); end if;
  m0 := (p_month || '-01')::date;
  m1 := (m0 + interval '1 month')::date;
  select jsonb_build_object('ok', true, 'classes', coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id, 'name', c.name,
      'days', (select count(distinct a.day) from attendance a where a.class_id = c.id and a.day >= m0 and a.day < m1),
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'roll', s.roll,
                              'parent_name', s.parent_name, 'parent_phone', s.parent_phone,
                              'p', coalesce(x.p, 0), 'a', coalesce(x.a, 0), 'l', coalesce(x.l, 0)) order by (case when s.roll ~ '^[0-9]+$' then s.roll::int end) nulls last, s.seq)
                            from students s
                            left join (select student_id,
                                              count(*) filter (where status = 'p') as p,
                                              count(*) filter (where status = 'a') as a,
                                              count(*) filter (where status = 'l') as l
                                       from attendance where day >= m0 and day < m1 group by student_id) x on x.student_id = s.id
                            where s.class_id = c.id), '[]'::jsonb)
    ) order by c.sort_order, c.name), '[]'::jsonb))
  into res from classes c;
  return res;
end $$;

create or replace function public.admin_import_students(p_pin text, p_class uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; r jsonb; n text; ph text; rl text; added int := 0; c int;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if not exists (select 1 from classes where id = p_class) then return jsonb_build_object('ok', false, 'error', 'Class not found.'); end if;
  if jsonb_typeof(p_rows) <> 'array' then return jsonb_build_object('ok', false, 'error', 'Invalid list.'); end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    n  := left(trim(coalesce(r->>'name', '')), 80);
    ph := left(trim(coalesce(r->>'phone', '')), 20);
    rl := left(trim(coalesce(r->>'roll', '')), 10);
    if ph !~ '^[0-9+ -]*$' then ph := ''; end if;
    if n <> '' then
      insert into students (class_id, name, parent_phone, monthly_fee, roll)
      values (p_class, n, ph, (select default_fee from classes where id = p_class), rl) on conflict (class_id, name) do nothing;
      get diagnostics c = row_count;
      added := added + c;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'added', added);
end $$;

-- Saving a student now also saves the roll number (replaces the older 5-argument version)
drop function if exists public.admin_save_student(text, uuid, text, text, int);

create or replace function public.admin_save_student(p_pin text, p_student uuid, p_roll text, p_parent_name text, p_parent_phone text, p_fee int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; ph text := left(trim(coalesce(p_parent_phone, '')), 20);
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if ph !~ '^[0-9+ -]*$' then return jsonb_build_object('ok', false, 'error', 'Phone number can only have digits, spaces, + and -.'); end if;
  if p_fee is null or p_fee < 0 or p_fee > 10000000 then return jsonb_build_object('ok', false, 'error', 'Fee must be a number from 0 upwards.'); end if;
  update students set roll = left(trim(coalesce(p_roll, '')), 10), parent_name = left(trim(coalesce(p_parent_name, '')), 80),
         parent_phone = ph, monthly_fee = p_fee where id = p_student;
  return jsonb_build_object('ok', true);
end $$;

-- Permissions: the app may call every function except the ones starting with _
do $$
declare r record;
begin
  for r in select p.oid::regprocedure as sig, p.proname
           from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
    if left(r.proname, 1) <> '_' then
      execute format('grant execute on function %s to anon, authenticated', r.sig);
    end if;
  end loop;
end $$;
