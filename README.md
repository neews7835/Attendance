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
