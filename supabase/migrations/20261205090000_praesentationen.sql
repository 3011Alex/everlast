-- Präsentation aus den Quellen eines Notebooks (ADR 0011).
--
-- Ablauf: Der Nutzer legt die Zeile an (eine Präsentation je Notebook; „neu erstellen“ löscht die alte und legt neu
-- an), ein Trigger reiht {presentation_id} in die Queue „praesentation“ ein. Der Worker
-- (Rolle ingest_worker) liest die Abschnitte NUR über praesentation_abschnitte – kein Spaltenrecht auf Chunk-Inhalte
-- oder Titel (ADR 0003) –, lässt das Sprachmodell die Folien schreiben und speichert das Ergebnis.

-- Sperren und Laufzeit begrenzen: lieber abbrechen als die Produktion blockieren
set lock_timeout = '5s';
set statement_timeout = '60s';

create table public.presentations (
  id uuid primary key default gen_random_uuid(),
  notebook_id uuid not null unique references public.notebooks (id) on delete cascade,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'processing', 'ready', 'failed')),
  error text,
  titel text check (char_length(titel) <= 200),
  -- [{titel, punkte: [{text, quellen: [n]}]}] und [{n, source_id, page, titel, auszug}]; geschrieben nur vom Worker
  folien jsonb not null default '[]'::jsonb,
  quellen jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Höchstens eine laufende Präsentation je Nutzer: das Modell auf der CPU rechnet ohnehin nacheinander. Als Index
-- statt Abfrage in der Funktion, damit auch gleichzeitige Anforderungen sicher scheitern (23505).
-- Tabelle in dieser Migration neu und leer: ein normaler Index sperrt hier nichts.
-- squawk-ignore-file require-concurrent-index-creation
create unique index presentations_eine_laufende on public.presentations (owner_id)
  where status in ('pending', 'processing');
create index presentations_owner_idx on public.presentations (owner_id);

revoke all on public.presentations from anon, authenticated;
grant select, delete on public.presentations to authenticated;
alter table public.presentations enable row level security;
create policy presentations_select on public.presentations for select to authenticated
  using (owner_id = (select auth.uid()));
create policy presentations_delete on public.presentations for delete to authenticated
  using (owner_id = (select auth.uid()));

select pgmq.create('praesentation');

-- Anfordern als Nutzer per INSERT (nur notebook_id): RLS prüft Besitz und ob eine Quelle verarbeitet ist. Das
-- Einreihen übernimmt ein Trigger – Nutzer dürfen keine SECURITY-DEFINER-Funktion aufrufen (Invariante in pgTAP);
-- Trigger-Funktionen prüft Postgres beim Auslösen nicht auf EXECUTE. Läuft schon eine: 23505 (Indizes oben).
grant insert (notebook_id) on public.presentations to authenticated;
create policy presentations_insert on public.presentations for insert to authenticated
  with check (
    owner_id = (select auth.uid())
    and status = 'pending'
    and exists (
      select 1 from public.notebooks n
      where n.id = presentations.notebook_id and n.owner_id = (select auth.uid())
    )
    and exists (
      select 1 from public.sources s where s.notebook_id = presentations.notebook_id and s.status = 'ready'
    )
  );

create function public.praesentation_einreihen()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform pgmq.send(queue_name => 'praesentation', msg => jsonb_build_object('presentation_id', new.id));
  return null;
end;
$$;

revoke execute on function public.praesentation_einreihen() from public, anon, authenticated;
create trigger presentations_einreihen after insert on public.presentations
  for each row when (new.status = 'pending') execute function public.praesentation_einreihen();

-- Abschnitte für den Worker: nur für eine Präsentation, die er gerade bearbeitet (processing), nur aus deren Notebook
-- und nur verarbeitete Quellen. Je Quelle gleichmäßig verteilte Abschnitte (Stichprobe), insgesamt höchstens
-- p_max – bei großen Notebooks ist die Präsentation damit ein Überblick, kein vollständiger Auszug (ADR 0011).
create function public.praesentation_abschnitte(p_presentation_id uuid, p_max integer)
returns table (source_id uuid, titel text, page integer, content text)
language sql
stable
security definer
set search_path = ''
as $$
  with p as (
    select notebook_id from public.presentations where id = p_presentation_id and status = 'processing'
  ),
  q as (
    select s.id, s.title, count(*) over () as quellen
    from public.sources s join p on s.notebook_id = p.notebook_id
    where s.status = 'ready'
  ),
  c as (
    select c.source_id, q.title, c.page, c.content, c.chunk_index,
           row_number() over (partition by c.source_id order by c.chunk_index) as nr,
           count(*) over (partition by c.source_id) as anzahl,
           -- Abschnitte je Quelle: gleicher Anteil am Budget, mindestens einer
           greatest(1, least(greatest(p_max, 1), 40) / q.quellen) as je_quelle
    from public.chunks c join q on q.id = c.source_id
  )
  select source_id, title, page, content from c
  where (nr - 1) % greatest(1, ceil(anzahl::numeric / je_quelle)::integer) = 0
  -- reihum: erst der erste Abschnitt jeder Quelle, dann der zweite … – das Zeichenbudget des Workers schneidet so
  -- gleichmäßig ab statt ganze Quellen
  order by nr, source_id
  limit least(greatest(p_max, 1), 40);
$$;

revoke execute on function public.praesentation_abschnitte(uuid, integer) from public, anon, authenticated;
grant execute on function public.praesentation_abschnitte(uuid, integer) to ingest_worker;

-- Worker: Status und Ergebnis schreiben, sonst nichts (keine Inhalte lesen, nichts anlegen oder löschen)
grant select (id, status), update (status, error, titel, folien, quellen, updated_at)
  on public.presentations to ingest_worker;
create policy presentations_worker_select on public.presentations for select to ingest_worker using (true);
-- Nur offene Präsentationen: Der Worker kann eine abgeschlossene nicht wieder auf processing setzen und sich so
-- über praesentation_abschnitte Abschnitte beliebiger Notebooks holen
create policy presentations_worker_update on public.presentations for update to ingest_worker
  using (status in ('pending', 'processing')) with check (status in ('processing', 'ready', 'failed'));

-- Queue-Zugriff wie bei „ingest“ (Migration 3): lesen, Sichtbarkeit verlängern, archivieren – nicht einreihen
grant select, delete on pgmq.q_praesentation to ingest_worker;
grant update (vt, read_ct) on pgmq.q_praesentation to ingest_worker;
grant select, insert on pgmq.a_praesentation to ingest_worker;
