-- 007_storage_bucket.sql
-- Storage bucket for PDF uploads and AI-cropped question diagrams.

insert into storage.buckets (id, name, public)
values ('question-assets', 'question-assets', true)
on conflict (id) do nothing;

drop policy if exists "question_assets_read" on storage.objects;
create policy "question_assets_read"
  on storage.objects for select
  using (bucket_id = 'question-assets');

drop policy if exists "question_assets_auth_insert" on storage.objects;
create policy "question_assets_auth_insert"
  on storage.objects for insert
  with check (bucket_id = 'question-assets' and auth.role() = 'authenticated');

drop policy if exists "question_assets_auth_update" on storage.objects;
create policy "question_assets_auth_update"
  on storage.objects for update
  using (bucket_id = 'question-assets' and auth.role() = 'authenticated');

drop policy if exists "question_assets_auth_delete" on storage.objects;
create policy "question_assets_auth_delete"
  on storage.objects for delete
  using (bucket_id = 'question-assets' and auth.role() = 'authenticated');
