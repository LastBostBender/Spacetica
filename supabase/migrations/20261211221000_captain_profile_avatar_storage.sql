insert into storage.buckets (
  id,
  name,
  public,
  file_size_limit,
  allowed_mime_types
)
values (
  'captain-avatars',
  'captain-avatars',
  true,
  81920,
  array['image/jpeg', 'image/png', 'image/webp', 'image/avif']::text[]
)
on conflict (id) do update
set
  name = excluded.name,
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Captain avatars are readable by owner" on storage.objects;
drop policy if exists "Captain avatars can be uploaded by owner" on storage.objects;
drop policy if exists "Captain avatars can be updated by owner" on storage.objects;
drop policy if exists "Captain avatars can be deleted by owner" on storage.objects;

create policy "Captain avatars are readable by owner"
on storage.objects
for select
to authenticated
using (
  bucket_id = 'captain-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

create policy "Captain avatars can be uploaded by owner"
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'captain-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

create policy "Captain avatars can be updated by owner"
on storage.objects
for update
to authenticated
using (
  bucket_id = 'captain-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
)
with check (
  bucket_id = 'captain-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

create policy "Captain avatars can be deleted by owner"
on storage.objects
for delete
to authenticated
using (
  bucket_id = 'captain-avatars'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);
