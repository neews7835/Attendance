-- The Best Future School: update 3 (master password)
-- A master password opens the admin and every class. It cannot be changed from the app.
-- The password itself is NEVER stored in this repository. Its hash is set once, directly
-- in the database, under settings.key = 'master_hash' (see README). Safe to run again.

create or replace function public._master_ok(p_pin text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select p_pin is not null and exists (
    select 1 from settings where key = 'master_hash' and value = crypt(p_pin, value));
$$;

create or replace function public._auth_admin(p_pin text) returns text
language plpgsql security definer set search_path = public, extensions as $$
begin
  if (select count(*) from login_failures where bucket = 'admin' and at > now() - interval '10 minutes') >= 10 then
    return 'Too many wrong attempts. Try again in 10 minutes.';
  end if;
  if _master_ok(p_pin) then return null; end if;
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
  if (select count(*) from login_failures where bucket = p_class::text and at > now() - interval '10 minutes') >= 10 then
    return 'Too many wrong attempts. Try again in 10 minutes.';
  end if;
  if _master_ok(p_pin) then return null; end if;
  if h is null then
    insert into login_failures (bucket) values (p_class::text);
    return 'No PIN is set for this class yet. Ask the admin.';
  end if;
  if p_pin is null or h <> crypt(p_pin, h) then
    insert into login_failures (bucket) values (p_class::text);
    return 'Wrong class PIN.';
  end if;
  return null;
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
