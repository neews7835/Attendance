-- The Best Future School: update 4 (notices and homework on the school website)
-- The admin chooses which notices appear on the public website. The website can read ONLY those,
-- through public_notices(). Run it again at any time; it is safe.

alter table public.notices add column if not exists on_web boolean not null default false;

create or replace function public.admin_notices(p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text; res jsonb;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'class_id', n.class_id, 'class_name', n.cname, 'kind', n.kind,
           'body', n.body, 'day', n.day, 'author', n.author, 'on_web', n.on_web) order by n.day desc, n.created_at desc), '[]'::jsonb)
  into res from (select x.*, c.name as cname from notices x left join classes c on c.id = x.class_id
                 order by x.day desc, x.created_at desc limit 60) n;
  return jsonb_build_object('ok', true, 'notices', res);
end $$;

drop function if exists public.admin_post_notice(text, uuid, text, text);
create or replace function public.admin_post_notice(p_pin text, p_class uuid, p_kind text, p_body text, p_on_web boolean default false) returns jsonb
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
  insert into notices (class_id, kind, body, author, on_web) values (p_class, p_kind, b, 'Admin', coalesce(p_on_web, false));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_set_notice_web(p_pin text, p_id uuid, p_on boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare err text;
begin
  err := _auth_admin(p_pin);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  update notices set on_web = coalesce(p_on, false) where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'Notice not found.'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- Public: no PIN. Returns only notices the admin marked for the website (last 45 days, at most 40),
-- and only the text, the date, the type and the class name. No author, no ids of students, nothing else.
create or replace function public.public_notices() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare res jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'class_name', n.cname, 'body', n.body, 'day', n.day)
           order by n.day desc, n.created_at desc), '[]'::jsonb)
  into res from (select x.*, c.name as cname from notices x left join classes c on c.id = x.class_id
                 where x.on_web and x.day >= current_date - 45
                 order by x.day desc, x.created_at desc limit 40) n;
  return jsonb_build_object('ok', true, 'notices', res);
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
