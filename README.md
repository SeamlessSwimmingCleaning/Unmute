# This is Unmute

This is a Discord-like chat app. It is available for use on any devices. I made it so that I can chat to my friends in an organized matter, on Chromebooks, WITHOUT GOGAURDIAN BLOCK IT.

## Devices That I've Tested (and know work for sure)

Apple Phone
Apple Mac
Apple Tablet
Chromebook

### Thank you for reading, have a good day

## Admin and moderator tools

Apply `supabase/migrations/20261218000000_admin_moderation.sql` in the Supabase SQL Editor. To grant the first admin, run this query there after replacing the placeholder with the email used to sign in to Unmute:

```sql
insert into public.unmute_user_roles (user_id, role)
select id, 'admin'
from auth.users
where lower(email) = lower('YOUR_SIGN_IN_EMAIL')
on conflict (user_id) do update set role = 'admin';
```

Confirm that the query inserted or updated exactly one row. Admins and moderators can enable or disable their powers from the user panel. Admins can promote members, remove moderator roles, delete messages, and manage the censored-word list. Moderators can change group names and photos while their powers are enabled. Group owners retain their existing ability to change their own group's name and photo.

Word filtering affects message display and new messages are stored unmodified. Messages already stored with asterisks cannot be recovered by removing a word from the list.
