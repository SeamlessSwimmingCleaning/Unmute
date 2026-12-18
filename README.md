# This is Unmute

This is a Discord-like chat app. It is available for use on any devices. I made it so that I can chat to my friends in an organized matter, on Chromebooks, WITHOUT GOGAURDIAN BLOCK IT.

## Devices That I've Tested (and know work for sure)

Apple Phone
Apple Mac
Apple Tablet
Chromebook

### Thank you for reading, have a good day

## Supabase schema

The app expects `public.profiles.avatar_path` for profile pictures. If profile editing reports that this column is missing, apply [`supabase/migrations/20261218000000_add_profiles_avatar_path.sql`](supabase/migrations/20261218000000_add_profiles_avatar_path.sql) in the Supabase SQL Editor. The GitHub Pages deploy workflow publishes the frontend and does not apply database migrations.
