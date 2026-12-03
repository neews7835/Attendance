# The Best Future School - Attendance

Daily attendance for every class. Teachers mark their own class with a class PIN. The admin sees all classes in one place and shares reports to the class WhatsApp groups.

## Files

- `index.html` - the whole app (web page)
- `config.js` - database address and publishable key
- `supabase/schema.sql` - database tables and functions (run once in Supabase)
- `manifest.webmanifest`, `icon-*.png`, `favicon.png`, `apple-touch-icon.png` - app name and round school logo icon

## Setup

1. Supabase > SQL Editor > paste `supabase/schema.sql` > Run.
2. Put the publishable key in `config.js`.
3. GitHub > Settings > Pages > Deploy from branch `main`, folder `/ (root)`.
4. Open the Pages address on a phone and use "Add to Home screen".

The starting admin PIN is `246810`. Change it in the app under Settings. Never put a `secret` or `service_role` key in this repository.
