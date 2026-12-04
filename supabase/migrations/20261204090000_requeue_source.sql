-- Retry für fehlgeschlagene Quellen: in EINER Transaktion zurück auf pending und neu einreihen.
--
-- Die Prüfsumme bleibt stehen: Die Edge Function hat vorher festgestellt, dass die Datei im Storage noch genau die
-- geprüfte ist (sonst 409, neu hochladen). Typ und Größe der Zeile bleiben damit belegt, und der Worker vergleicht
-- weiter gegen dieselbe Prüfsumme. Zwei gleichzeitige Retries: nur der erste findet die Quelle im Status failed.

-- Sperren und Laufzeit begrenzen: lieber abbrechen als die Produktion blockieren
set lock_timeout = '5s';
set statement_timeout = '60s';

create function public.requeue_source(p_source_id uuid, p_download_url text)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg_id bigint;
begin
  if p_download_url is null then
    raise exception 'Download-URL ist Pflicht';
  end if;
  update public.sources set status = 'pending', error = null, updated_at = now()
  where id = p_source_id and status = 'failed' and content_sha256 is not null;
  if not found then
    raise exception 'Quelle % existiert nicht oder ist nicht fehlgeschlagen', p_source_id;
  end if;
  select * into msg_id from pgmq.send(
    queue_name => 'ingest',
    msg => jsonb_build_object('source_id', p_source_id, 'url', p_download_url)
  );
  return msg_id;
end;
$$;

revoke execute on function public.requeue_source(uuid, text) from public, anon, authenticated;
grant execute on function public.requeue_source(uuid, text) to service_role;
