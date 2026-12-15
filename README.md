# The Best Future School - Attendance

Daily attendance, parent messages, fees, exam marks, homework and notices for every class.
Teachers use their own class PIN. The admin sees everything and shares to the WhatsApp groups.

## Files

- `index.html` - the whole app (web page)
- `config.js` - database address and publishable key
- `supabase/schema.sql` - first database setup (run once)
- `supabase/update-1.sql` - adds parent phones, fees, marks, homework, notices, teacher attendance, reports, backup (run once after schema.sql)
- `manifest.webmanifest`, `sw.js`, `icon-*.png`, `favicon.png`, `apple-touch-icon.png` - install-on-phone support and the round school logo

## Setup

1. Supabase > SQL Editor > paste `supabase/schema.sql` > Run.
2. Supabase > SQL Editor > paste `supabase/update-1.sql` > Run.
3. Put the publishable key in `config.js`.
4. GitHub > Settings > Pages > Deploy from branch `main`, folder `/ (root)`.
5. Open the Pages address on a phone and use "Install app" / "Add to Home screen".

The starting admin PIN is `246810`. Change it in the app under More > Admin PIN.
Never put a `secret` or `service_role` key in this repository.

## Free plan notes

- The free Supabase database pauses after a week without use. Open the project in Supabase and press "Resume project".
- It has no automatic backups. Use More > Backup and downloads once a month.

## Notices on the school website

When the admin posts a notice or homework in the app, the box **Show on the school website** puts it on the public site
(https://the-best-future-school.github.io). Existing notices, including homework written by teachers, have a
**Show on website** / **Remove from website** button on the admin Notices tab. Only the admin can publish.
The website reads only those notices (text, date and class name) through `public_notices()`, for the last 45 days.
Website notices are public, so do not put children's names or private details in them. Database part: `supabase/update-4.sql`.

## Master password

`supabase/update-3.sql` adds a master password that opens the admin and every class. It cannot be
changed from the app. Its hash is stored in the database (`settings`, key `master_hash`), **never in this
repository**. To set or change it, run once in the Supabase SQL Editor (put your own password inside the quotes):

```sql
insert into public.settings(key,value) values('master_hash', extensions.crypt('YOUR-PASSWORD', extensions.gen_salt('bf')))
on conflict (key) do update set value = excluded.value;
```
