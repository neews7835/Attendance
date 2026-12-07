-- The Best Future School: update 1
-- Adds parent phone numbers, fees, exam marks, homework and notices, teacher attendance,
-- monthly reports and a backup export.
-- Run this AFTER schema.sql. Paste the whole file into Supabase > SQL Editor > New query > Run.
-- It is safe to run more than once. Existing data is kept.

-- ---------- Extra columns ----------
alter table public.students add column if not exists parent_name  text not null default '';
alter table public.students add column if not exists parent_phone text not null default '';
alter table public.students add column if not exists monthly_fee  int  not null default 0;
alter table public.classes  add column if not exists default_fee  int  not null default 0;

-- ---------- New tables ----------
create table if not exists public.fees (
  student_id uuid not null references public.students(id) on delete cascade,
  month      text not null check (month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  due        int  not null default 0,
  paid       int  not null default 0,
  paid_on    date,
  primary key (student_id, month)
);

create table if not exists public.exams (
  id         uuid primary key default gen_random_uuid(),
  class_id   uuid not null references public.classes(id) on delete cascade,
  title      text not null,
  subject    text not null,
  total      int  not null check (total > 0 and total <= 1000),
  exam_date  date not null default current_date,
  created_at timestamptz not null default now(),
  unique (class_id, title, subject)
);

create table if not exists public.marks (
  exam_id    uuid not null references public.exams(id) on delete cascade,
  student_id uuid not null references public.students(id) on delete cascade,
  obtained   numeric(6,2) not null check (obtained >= 0),
  primary key (exam_id, student_id)
);

create table if not exists public.notices (
  id         uuid primary key default gen_random_uuid(),
  class_id   uuid references public.classes(id) on delete cascade,   -- empty = whole school
  kind       text not null check (kind in ('homework', 'notice')),
  body       text not null,
  day        date not null default current_date,
  author     text not null default '',
  created_at timestamptz not null default now()
);

create table if not exists public.staff (
  id         uuid primary key default gen_random_uuid(),
  name       text not null unique,
  seq        bigserial,
  created_at timestamptz not null default now()
);

create table if not exists public.staff_attendance (
  day      date not null,
  staff_id uuid not null references public.staff(id) on delete cascade,
  status   text not null check (status in ('p', 'a', 'l')),
  primary key (day, staff_id)
);

alter table public.fees             enable row level security;
alter table public.exams            enable row level security;
alter table public.marks            enable row level security;
alter table public.notices          enable row level security;
alter table public.staff            enable row level security;
alter table public.staff_attendance enable row level security;
revoke all on public.fees, public.exams, public.marks, public.notices, public.staff, public.staff_attendance from anon, authenticated;

-- ---------- Internal helpers ----------
create or replace function public._exams_json(p_class uuid) returns jsonb
language sql security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', e.id, 'title', e.title, 'subject', e.subject, 'total', e.total, 'date', e.exam_date,
    'marks', coalesce((select jsonb_object_agg(m.student_id::text, m.obtained) from marks m where m.exam_id = e.id), '{}'::jsonb)
  ) order by e.exam_date desc, e.title, e.subject), '[]'::jsonb)
  from exams e where e.class_id = p_class;
$$;

-- ---------- Students: parent details and fee ----------
create or replace function public.admin_data(p_pin text, p_day date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select jsonb_build_object('ok', true, 'classes', coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id, 'name', c.name, 'teacher', c.teacher, 'wa_group', c.wa_group, 'fee', c.default_fee,
      'pin_set', c.pin_hash is not null,
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name,
                              'parent_name', s.parent_name, 'parent_phone', s.parent_phone, 'fee', s.monthly_fee) order by s.seq)
                            from students s where s.class_id = c.id), '[]'::jsonb),
      'marks', coalesce((select jsonb_object_agg(a.student_id::text, a.status)
                         from attendance a where a.class_id = c.id and a.day = p_day), '{}'::jsonb)
    ) order by c.sort_order, c.name), '[]'::jsonb))
  into res from classes c;
  return res;
end $$;

create or replace function public.admin_import_students(p_pin text, p_class uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; r jsonb; n text; ph text; added int := 0; c int;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if not exists (select 1 from classes where id = p_class) then return jsonb_build_object('ok', false, 'error', 'Class not found.'); end if;
  if jsonb_typeof(p_rows) <> 'array' then return jsonb_build_object('ok', false, 'error', 'Invalid list.'); end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    n  := left(trim(coalesce(r->>'name', '')), 80);
    ph := left(trim(coalesce(r->>'phone', '')), 20);
    if ph !~ '^[0-9+ -]*$' then ph := ''; end if;
    if n <> '' then
      insert into students (class_id, name, parent_phone, monthly_fee)
      values (p_class, n, ph, (select default_fee from classes where id = p_class)) on conflict (class_id, name) do nothing;
      get diagnostics c = row_count;
      added := added + c;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'added', added);
end $$;

create or replace function public.admin_save_student(p_pin text, p_student uuid, p_parent_name text, p_parent_phone text, p_fee int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; ph text := left(trim(coalesce(p_parent_phone, '')), 20);
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if ph !~ '^[0-9+ -]*$' then return jsonb_build_object('ok', false, 'error', 'Phone number can only have digits, spaces, + and -.'); end if;
  if p_fee is null or p_fee < 0 or p_fee > 10000000 then return jsonb_build_object('ok', false, 'error', 'Fee must be a number from 0 upwards.'); end if;
  update students set parent_name = left(trim(coalesce(p_parent_name, '')), 80), parent_phone = ph, monthly_fee = p_fee where id = p_student;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Fees ----------
create or replace function public.admin_set_class_fee(p_pin text, p_class uuid, p_fee int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if p_fee is null or p_fee < 0 or p_fee > 10000000 then return jsonb_build_object('ok', false, 'error', 'Fee must be a number from 0 upwards.'); end if;
  update classes set default_fee = p_fee where id = p_class;
  update students set monthly_fee = p_fee where class_id = p_class;
  return jsonb_build_object('ok', true);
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
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name,
                              'parent_name', s.parent_name, 'parent_phone', s.parent_phone, 'fee', s.monthly_fee,
                              'due', coalesce(f.due, s.monthly_fee), 'paid', coalesce(f.paid, 0)) order by s.seq)
                            from students s left join fees f on f.student_id = s.id and f.month = p_month
                            where s.class_id = c.id), '[]'::jsonb)
    ) order by c.sort_order, c.name), '[]'::jsonb))
  into res from classes c;
  return res;
end $$;

create or replace function public.admin_set_paid(p_pin text, p_student uuid, p_month text, p_paid int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; fee int;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then return jsonb_build_object('ok', false, 'error', 'Invalid month.'); end if;
  if p_paid is null or p_paid < 0 or p_paid > 10000000 then return jsonb_build_object('ok', false, 'error', 'Amount must be a number from 0 upwards.'); end if;
  select monthly_fee into fee from students where id = p_student;
  if not found then return jsonb_build_object('ok', false, 'error', 'Student not found.'); end if;
  insert into fees (student_id, month, due, paid, paid_on) values (p_student, p_month, fee, p_paid, current_date)
  on conflict (student_id, month) do update set paid = excluded.paid, paid_on = excluded.paid_on;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Exams and marks ----------
create or replace function public.teacher_exams(p_class uuid, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  return jsonb_build_object('ok', true, 'exams', _exams_json(p_class));
end $$;

create or replace function public.teacher_add_exam(p_class uuid, p_pin text, p_title text, p_subject text, p_total int, p_date date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; t text := left(trim(coalesce(p_title, '')), 60); s text := left(trim(coalesce(p_subject, '')), 60);
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if t = '' or s = '' then return jsonb_build_object('ok', false, 'error', 'Enter the exam name and the subject.'); end if;
  if p_total is null or p_total < 1 or p_total > 1000 then return jsonb_build_object('ok', false, 'error', 'Total marks must be between 1 and 1000.'); end if;
  begin
    insert into exams (class_id, title, subject, total, exam_date) values (p_class, t, s, p_total, coalesce(p_date, current_date));
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'This subject already exists in that exam.');
  end;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.teacher_save_marks(p_class uuid, p_pin text, p_exam uuid, p_marks jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; tot int; k text; v jsonb; num numeric;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select total into tot from exams where id = p_exam and class_id = p_class;
  if not found then return jsonb_build_object('ok', false, 'error', 'Exam not found.'); end if;
  if p_marks is null or jsonb_typeof(p_marks) <> 'object' then return jsonb_build_object('ok', false, 'error', 'Invalid marks.'); end if;
  -- check everything first, so nothing is saved if one number is wrong
  for k, v in select * from jsonb_each(p_marks) loop
    if jsonb_typeof(v) = 'number' then
      num := (v #>> '{}')::numeric;
      if num < 0 or num > tot then
        return jsonb_build_object('ok', false, 'error', 'Marks must be between 0 and ' || tot || '.');
      end if;
    elsif jsonb_typeof(v) <> 'null' then
      return jsonb_build_object('ok', false, 'error', 'Marks must be numbers.');
    end if;
  end loop;
  for k, v in select * from jsonb_each(p_marks) loop
    if k !~ '^[0-9a-f-]{36}$' then continue; end if;
    if not exists (select 1 from students where id = k::uuid and class_id = p_class) then continue; end if;
    if jsonb_typeof(v) = 'null' then
      delete from marks where exam_id = p_exam and student_id = k::uuid;
    else
      insert into marks (exam_id, student_id, obtained) values (p_exam, k::uuid, (v #>> '{}')::numeric)
      on conflict (exam_id, student_id) do update set obtained = excluded.obtained;
    end if;
  end loop;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.teacher_delete_exam(p_class uuid, p_pin text, p_exam uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  delete from exams where id = p_exam and class_id = p_class;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_exams(p_pin text, p_class uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  return jsonb_build_object('ok', true, 'exams', _exams_json(p_class));
end $$;

-- ---------- Homework and notices ----------
create or replace function public.teacher_notices(p_class uuid, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'class_id', n.class_id, 'kind', n.kind, 'body', n.body,
           'day', n.day, 'author', n.author) order by n.day desc, n.created_at desc), '[]'::jsonb)
  into res from (select * from notices where class_id = p_class or class_id is null
                 order by day desc, created_at desc limit 40) n;
  return jsonb_build_object('ok', true, 'notices', res);
end $$;

create or replace function public.teacher_post(p_class uuid, p_pin text, p_body text, p_day date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; b text := left(trim(coalesce(p_body, '')), 1000); who text;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if b = '' then return jsonb_build_object('ok', false, 'error', 'Write the homework first.'); end if;
  select teacher into who from classes where id = p_class;
  insert into notices (class_id, kind, body, day, author) values (p_class, 'homework', b, coalesce(p_day, current_date), coalesce(who, ''));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.teacher_delete_notice(p_class uuid, p_pin text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_class(p_class, p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  delete from notices where id = p_id and class_id = p_class;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_notices(p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'class_id', n.class_id, 'class_name', n.cname, 'kind', n.kind,
           'body', n.body, 'day', n.day, 'author', n.author) order by n.day desc, n.created_at desc), '[]'::jsonb)
  into res from (select x.*, c.name as cname from notices x left join classes c on c.id = x.class_id
                 order by x.day desc, x.created_at desc limit 60) n;
  return jsonb_build_object('ok', true, 'notices', res);
end $$;

create or replace function public.admin_post_notice(p_pin text, p_class uuid, p_kind text, p_body text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; b text := left(trim(coalesce(p_body, '')), 1000);
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if b = '' then return jsonb_build_object('ok', false, 'error', 'Write the notice first.'); end if;
  if p_kind not in ('homework', 'notice') then return jsonb_build_object('ok', false, 'error', 'Invalid type.'); end if;
  if p_class is not null and not exists (select 1 from classes where id = p_class) then
    return jsonb_build_object('ok', false, 'error', 'Class not found.');
  end if;
  insert into notices (class_id, kind, body, author) values (p_class, p_kind, b, 'Admin');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_delete_notice(p_pin text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  delete from notices where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Teachers' own attendance ----------
create or replace function public.admin_staff(p_pin text, p_day date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'status', a.status) order by s.seq), '[]'::jsonb)
  into res from staff s left join staff_attendance a on a.staff_id = s.id and a.day = p_day;
  return jsonb_build_object('ok', true, 'staff', res);
end $$;

create or replace function public.admin_add_staff(p_pin text, p_names text[]) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; n text; added int := 0; c int;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  foreach n in array coalesce(p_names, '{}') loop
    n := left(trim(n), 80);
    if n <> '' then
      insert into staff (name) values (n) on conflict (name) do nothing;
      get diagnostics c = row_count;
      added := added + c;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'added', added);
end $$;

create or replace function public.admin_delete_staff(p_pin text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  delete from staff where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_mark_staff(p_pin text, p_day date, p_staff uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  if p_day is null or p_day > current_date + 1 then return jsonb_build_object('ok', false, 'error', 'This date is not allowed.'); end if;
  if coalesce(p_status, '') = '' then
    delete from staff_attendance where day = p_day and staff_id = p_staff;
  elsif p_status in ('p', 'a', 'l') then
    insert into staff_attendance (day, staff_id, status) values (p_day, p_staff, p_status)
    on conflict (day, staff_id) do update set status = excluded.status;
  else
    return jsonb_build_object('ok', false, 'error', 'Invalid status.');
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Monthly report ----------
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
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name,
                              'parent_name', s.parent_name, 'parent_phone', s.parent_phone,
                              'p', coalesce(x.p, 0), 'a', coalesce(x.a, 0), 'l', coalesce(x.l, 0)) order by s.seq)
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

-- ---------- Backup export ----------
create or replace function public.admin_backup(p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  return jsonb_build_object('ok', true, 'school', 'The Best Future School', 'saved_at', now(),
    'classes',          (select coalesce(jsonb_agg(to_jsonb(c) - 'pin_hash'), '[]'::jsonb) from classes c),
    'students',         (select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) from students s),
    'attendance',       (select coalesce(jsonb_agg(to_jsonb(a)), '[]'::jsonb) from attendance a),
    'fees',             (select coalesce(jsonb_agg(to_jsonb(f)), '[]'::jsonb) from fees f),
    'exams',            (select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb) from exams e),
    'marks',            (select coalesce(jsonb_agg(to_jsonb(m)), '[]'::jsonb) from marks m),
    'notices',          (select coalesce(jsonb_agg(to_jsonb(n)), '[]'::jsonb) from notices n),
    'staff',            (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from staff t),
    'staff_attendance', (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from staff_attendance x));
end $$;

-- ---------- Permissions: the app may call every function except the ones starting with _ ----------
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
