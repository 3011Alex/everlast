-- Grundschema: Notebooks, Quellen, Chunks (mit Embeddings), Chat-Nachrichten.
-- Jede Zeile gehört genau einem Nutzer (owner_id); Row Level Security erzwingt das für jede Abfrage.

-- Sperren und Laufzeit begrenzen: lieber abbrechen als die Produktion blockieren
set lock_timeout = '5s';
set statement_timeout = '60s';

create extension if not exists vector with schema extensions;

-- Supabase gibt neuen Objekten in public per Default Rechte für anon/authenticated. Für alles, was künftige
-- Migrationen anlegen, drehen wir das um: Rechte werden immer explizit vergeben.
alter default privileges revoke execute on functions from public;
alter default privileges in schema public revoke execute on functions from anon, authenticated;
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;

create table public.notebooks (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title text not null check (char_length(title) between 1 and 200),
  created_at timestamptz not null default now()
);

create table public.sources (
  id uuid primary key default gen_random_uuid(),
  notebook_id uuid not null references public.notebooks (id) on delete cascade,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title text not null check (char_length(title) between 1 and 300),
  -- <nutzer-id>/<dateiname>; keine Pfad-Tricks wie '..' oder Unterordner
  storage_path text not null unique check (
    storage_path ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9][A-Za-z0-9._-]{0,200}$'
    and storage_path !~ '\.\.'
  ),
  -- Prüfsumme der geprüften Datei, gesetzt beim Einreihen (enqueue_source); der Worker vergleicht sie vor der
  -- Verarbeitung. Gesetzte Prüfsumme heißt „eingereiht"; ohne sie verlässt eine Quelle den Status pending nicht.
  content_sha256 text check (content_sha256 ~ '^[0-9a-f]{64}$'),
  mime_type text not null check (mime_type in ('application/pdf', 'text/plain', 'text/markdown')),
  size_bytes bigint not null check (size_bytes > 0 and size_bytes <= 20 * 1024 * 1024),
  status text not null default 'pending' check (status in ('pending', 'processing', 'ready', 'failed')),
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (status = 'pending' or content_sha256 is not null)
);

create table public.chunks (
  id bigint generated always as identity primary key,
  source_id uuid not null references public.sources (id) on delete cascade,
  notebook_id uuid not null references public.notebooks (id) on delete cascade,
  owner_id uuid not null references auth.users (id) on delete cascade,
  chunk_index integer not null,
  page integer,
  content text not null,
  embedding extensions.vector(1024) not null,
  unique (source_id, chunk_index)
);

create table public.messages (
  id uuid primary key default gen_random_uuid(),
  notebook_id uuid not null references public.notebooks (id) on delete cascade,
  owner_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  role text not null check (role in ('user', 'assistant')),
  content text not null check (char_length(content) <= 20000),
  citations jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now()
);

-- Indizes für die Fremdschlüssel und die Zugriffsmuster (alles läuft pro Notebook).
-- Bewusst KEIN HNSW-Index: Mit RLS filtert Postgres erst nach der Nachbarsuche – ein Nutzer bekäme bei
-- vielen Mandanten zu wenige Treffer. Die exakte Suche innerhalb eines Notebooks ist schnell genug (ADR 0003).
-- Tabellen sind in dieser Migration neu und leer: ein normaler Index sperrt hier nichts.
-- squawk-ignore-file require-concurrent-index-creation
create index notebooks_owner_idx on public.notebooks (owner_id);
create index sources_notebook_idx on public.sources (notebook_id);
create index sources_owner_idx on public.sources (owner_id);
create index chunks_notebook_idx on public.chunks (notebook_id);
create index chunks_owner_idx on public.chunks (owner_id);
create index messages_notebook_created_idx on public.messages (notebook_id, created_at);
create index messages_owner_idx on public.messages (owner_id);

-- Rechte: Supabase vergibt per Default alles an anon/authenticated. Wir nehmen alles weg und geben nur gezielt.
revoke all on public.notebooks, public.sources, public.chunks, public.messages from anon, authenticated;
revoke all on sequence public.chunks_id_seq from anon, authenticated;

grant select, insert, update, delete on public.notebooks to authenticated;
grant select, delete on public.sources to authenticated;
-- Anlegen nur mit den Feldern, die der Nutzer bestimmen darf. Status, Prüfsumme und Fehler setzen nur
-- enqueue_source (service_role) und der Worker.
grant insert (notebook_id, title, storage_path, mime_type, size_bytes) on public.sources to authenticated;
grant select on public.chunks to authenticated;
grant select, insert on public.messages to authenticated;
-- Nur der Titel eines Notebooks ist änderbar, nicht der Besitzer
revoke update on public.notebooks from authenticated;
grant update (title) on public.notebooks to authenticated;

alter table public.notebooks enable row level security;
alter table public.sources enable row level security;
alter table public.chunks enable row level security;
alter table public.messages enable row level security;

-- notebooks: nur eigene
create policy notebooks_select on public.notebooks for select to authenticated
  using (owner_id = (select auth.uid()));
create policy notebooks_insert on public.notebooks for insert to authenticated
  with check (owner_id = (select auth.uid()));
create policy notebooks_update on public.notebooks for update to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid()));
create policy notebooks_delete on public.notebooks for delete to authenticated
  using (owner_id = (select auth.uid()));

-- sources: eigene lesen/löschen; anlegen nur im EIGENEN Notebook und nur für den eigenen Storage-Ordner
create policy sources_select on public.sources for select to authenticated
  using (owner_id = (select auth.uid()));
create policy sources_insert on public.sources for insert to authenticated
  with check (
    owner_id = (select auth.uid())
    and status = 'pending'
    and storage_path like (select auth.uid())::text || '/%'
    and exists (
      select 1 from public.notebooks n
      where n.id = sources.notebook_id and n.owner_id = (select auth.uid())
    )
    -- Die Quelle muss auf eine vorhandene, selbst hochgeladene Datei zeigen
    and exists (
      select 1 from storage.objects o
      where o.bucket_id = 'sources' and o.name = sources.storage_path
        and o.owner_id = (select auth.uid())::text
    )
  );
create policy sources_delete on public.sources for delete to authenticated
  using (owner_id = (select auth.uid()));

-- chunks: Nutzer lesen nur, geschrieben wird ausschließlich vom Ingest-Worker (eigene Rolle, Migration 3)
create policy chunks_select on public.chunks for select to authenticated
  using (owner_id = (select auth.uid()));

-- messages: eigene lesen; anlegen nur im eigenen Notebook
create policy messages_select on public.messages for select to authenticated
  using (owner_id = (select auth.uid()));
create policy messages_insert on public.messages for insert to authenticated
  with check (
    owner_id = (select auth.uid())
    and exists (
      select 1 from public.notebooks n
      where n.id = messages.notebook_id and n.owner_id = (select auth.uid())
    )
  );

-- Vektorsuche innerhalb eines Notebooks. SECURITY INVOKER (Standard): RLS des Aufrufers gilt,
-- eine fremde notebook_id liefert einfach keine Zeilen.
create function public.match_chunks(
  p_notebook_id uuid,
  p_embedding extensions.vector(1024),
  p_k integer default 8
)
returns table (chunk_id bigint, source_id uuid, page integer, content text, similarity double precision)
language sql
stable
security invoker
set search_path = ''
as $$
  select c.id, c.source_id, c.page, c.content,
         1 - (c.embedding operator(extensions.<=>) p_embedding) as similarity
  from public.chunks c
  where c.notebook_id = p_notebook_id
  order by c.embedding operator(extensions.<=>) p_embedding
  limit least(greatest(p_k, 1), 20);
$$;

revoke execute on function public.match_chunks(uuid, extensions.vector, integer) from public, anon;
grant execute on function public.match_chunks(uuid, extensions.vector, integer) to authenticated;
