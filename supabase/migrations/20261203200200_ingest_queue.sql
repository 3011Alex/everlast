-- Ingest-Queue (pgmq) und die eingeschränkte Rolle des Workers.
--
-- Ablauf: Die Edge Function register-source legt die Quelle als Nutzer an und reiht danach über
-- public.enqueue_source (nur service_role) eine Nachricht {source_id, url} ein. Der Worker meldet sich als
-- ingest_worker an: Er darf die Queue lesen, den Status seiner Quellen setzen und Chunks schreiben – sonst nichts.
-- Er hat keinen Supabase-Schlüssel; die Datei lädt er über eine zeitlich begrenzte signierte URL.

-- Sperren und Laufzeit begrenzen: lieber abbrechen als die Produktion blockieren
set lock_timeout = '5s';
set statement_timeout = '60s';

create extension if not exists pgmq;
select pgmq.create('ingest');

-- Einreihen nur serverseitig (Edge Function mit Service-Key), nie direkt durch Nutzer. Die Edge Function hat die
-- Datei geprüft und übergibt deren Prüfsumme; der Worker vergleicht die heruntergeladene Datei damit.
-- Genau einmal je Quelle: Eine gesetzte Prüfsumme markiert „eingereiht". Ein Retry setzt status = 'pending' und
-- content_sha256 = null zurück und reiht dann neu ein.
create function public.enqueue_source(p_source_id uuid, p_sha256 text, p_download_url text)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg_id bigint;
begin
  if p_sha256 is null or p_download_url is null then
    raise exception 'Prüfsumme und Download-URL sind Pflicht';
  end if;
  update public.sources set content_sha256 = p_sha256, updated_at = now()
  where id = p_source_id and status = 'pending' and content_sha256 is null;
  if not found then
    raise exception 'Quelle % existiert nicht, ist nicht pending oder schon eingereiht', p_source_id;
  end if;
  select * into msg_id from pgmq.send(
    queue_name => 'ingest',
    msg => jsonb_build_object('source_id', p_source_id, 'url', p_download_url)
  );
  return msg_id;
end;
$$;

revoke execute on function public.enqueue_source(uuid, text, text) from public, anon, authenticated;
grant execute on function public.enqueue_source(uuid, text, text) to service_role;

-- Rolle des Workers: ohne Login-Passwort angelegt; das Passwort setzt die jeweilige Umgebung
-- (lokal: OpenTofu, Cloud: Secret im Parameter Store) – nie im Repo.
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'ingest_worker') then
    create role ingest_worker nologin noinherit;
  end if;
end;
$$;

-- postgres (Admin) darf zur Prüfung in die Rolle wechseln, erbt aber keine ihrer Rechte
grant ingest_worker to postgres with inherit false, set true;

grant usage on schema public to ingest_worker;
grant usage on schema extensions to ingest_worker;
grant select (id, notebook_id, owner_id, mime_type, size_bytes, content_sha256, status),
  update (status, error, updated_at) on public.sources to ingest_worker;
-- Chunks: schreiben und (für idempotentes Ersetzen) löschen; lesen nur die Schlüssel, nie fremde Inhalte
grant select (id, source_id), insert, delete on public.chunks to ingest_worker;

-- Queue-Zugriff. pgmq-Funktionen laufen mit den Rechten des Aufrufers (SECURITY INVOKER); der Worker bekommt nur
-- die Funktionen, die er braucht, samt der internen Hilfsfunktionen, die diese aufrufen. Tabellenrechte: lesen,
-- Sichtbarkeit verlängern (nur vt/read_ct – Nachrichteninhalte kann er nicht umschreiben), löschen beim Archivieren.
-- Einreihen kann er nicht. scripts/db-sicherheit.sql prüft genau diese Rechte auch gegen andere Umgebungen.
grant usage on schema pgmq to ingest_worker;
grant select, delete on pgmq.q_ingest to ingest_worker;
grant update (vt, read_ct) on pgmq.q_ingest to ingest_worker;
grant select, insert on pgmq.a_ingest to ingest_worker; -- archive nutzt INSERT … RETURNING
grant execute on function pgmq.read(text, integer, integer, jsonb), pgmq.set_vt(text, bigint, integer),
  pgmq.archive(text, bigint), pgmq.format_table_name(text, text), pgmq.validate_queue_name(text) to ingest_worker;
-- pgmq gibt drop_queue ab Werk für PUBLIC frei (ohne Schema-Recht wirkungslos) – trotzdem eindeutig halten
revoke execute on function pgmq.drop_queue(text), pgmq.drop_queue(text, boolean) from public;

-- RLS gilt auch für den Worker (er hat kein BYPASSRLS) – daher explizite Policies
create policy sources_worker_select on public.sources for select to ingest_worker using (true);
create policy sources_worker_update on public.sources for update to ingest_worker
  using (true) with check (status in ('processing', 'ready', 'failed'));
create policy chunks_worker_select on public.chunks for select to ingest_worker using (true);
create policy chunks_worker_insert on public.chunks for insert to ingest_worker
  with check (
    exists (
      select 1 from public.sources s
      where s.id = chunks.source_id and s.notebook_id = chunks.notebook_id and s.owner_id = chunks.owner_id
    )
  );
create policy chunks_worker_delete on public.chunks for delete to ingest_worker using (true);
