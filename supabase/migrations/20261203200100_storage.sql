-- Privater Bucket für hochgeladene Quellen. Pfad-Konvention: <user-id>/<datei>.
-- Größe und MIME-Typ prüft Storage hier nur anhand der Angaben des Clients – die echte Prüfung
-- (Magic Bytes) macht die Edge Function register-source.

-- Sperren und Laufzeit begrenzen: lieber abbrechen als die Produktion blockieren
set lock_timeout = '5s';
set statement_timeout = '60s';

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('sources', 'sources', false, 20 * 1024 * 1024, array['application/pdf', 'text/plain', 'text/markdown'])
on conflict (id) do nothing;

create policy sources_objects_insert on storage.objects for insert to authenticated
  with check (
    bucket_id = 'sources'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy sources_objects_select on storage.objects for select to authenticated
  using (
    bucket_id = 'sources'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy sources_objects_delete on storage.objects for delete to authenticated
  using (
    bucket_id = 'sources'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );
-- Kein UPDATE: hochgeladene Dateien sind unveränderlich (neue Version = neue Quelle).
