# Quando e dove · raccolta condivisa

This is a trial for a trusted group. The public GitHub Pages frontend stays on
`curtaz.github.io`; photos and answers live in a separate Supabase project.

## Project setup

1. Create a Free Supabase project in an EU region.
2. Under **Authentication → Providers → Anonymous**, enable anonymous sign-ins.
   No email service is needed. Friends enter the group's invite code once per
   browser. Clearing browser data creates a new anonymous account; they can
   join again with the same code.
3. Paste `schema.sql` into the project's **SQL Editor** and run it once. It
   creates private Storage, database tables, policies and three RPC functions.
4. In the SQL Editor, run `select encode(extensions.gen_random_bytes(18), 'hex')
   as invite_code;`. Save the output privately. Then run:

   ```sql
   insert into public.invite_tokens(code_hash)
   values (encode(extensions.digest(convert_to('YOUR_CODE', 'UTF8'), 'sha256'), 'hex'));
   ```

   Replace `YOUR_CODE` with that output. Do not commit the code to GitHub.
   To revoke it, set `active = false` on its row in the SQL Editor.
5. In **Project Settings → API Keys**, copy the **Project URL** and the
   **publishable** (`sb_publishable_...`) key. Put them into
   `supabase-config.js`. Never copy a secret or `service_role` key into a
   webpage, GitHub or this chat.
6. Publish `shared.html` and `supabase-config.js` together on Pages. Use
   `https://curtaz.github.io/shared.html` during the trial; the current
   `index.html` continues serving the existing local-photo game.

## Current trial behavior

- Group membership is granted by a long random code, not individual email.
  Anyone who knows the code can join; share it only with your friends.
- Everyone in the group can upload a photo with manually chosen place and
  date. Photos are visible to the group immediately. Photos uploaded by a
  player are excluded from that player's game.
- The browser rescales images to at most 1800 pixels and stores a new JPEG,
  removing embedded EXIF/GPS from the photo bytes. The separately entered
  location and date are revealed after each guess.
- Signed image URLs expire after an hour. Refresh the game to get new links.
- There is no moderation screen or automatic backup yet. The owner can manage
  stored content in Supabase's dashboard.

The storage bucket accepts JPEG files up to 2 MB. `schema.sql` is designed for
a fresh project. Inspect existing policies before rerunning it on a used one.
