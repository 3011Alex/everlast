-- Sicherheitsrelevanter Zustand, den `supabase db diff` nicht sieht: Schema-, Tabellen-, Spalten- und
-- Funktionsrechte auf pgmq-Objekte und von ingest_worker (auch in auth/storage), Attribute und Mitgliedschaften
-- der Worker-Rolle, Bucket-Einstellungen (Daten). Nicht erfasst: Datenbank- und Parameterrechte, Rollen-
-- Einstellungen, neu angelegte Rollen (siehe ADR 0003).
-- Gibt jede Abweichung als Zeile aus; keine Ausgabe = ok. Aufruf über scripts/db-parity.sh.
set search_path = pg_catalog; -- Objektnamen immer schemaqualifiziert ausgeben, unabhängig vom Login
-- Leere ACL = Standardrechte des Objekttyps (bei Funktionen: EXECUTE für PUBLIC) – daher acldefault
with acl as (
  select 'schema ' || n.nspname as obj, n.nspname as schema, n.nspowner as owner, a.grantee, a.privilege_type
  from pg_namespace n, aclexplode(coalesce(n.nspacl, acldefault('n'::"char", n.nspowner))) a
  union all
  select 'relation ' || n.nspname || '.' || c.relname, n.nspname, c.relowner, a.grantee, a.privilege_type
  from pg_class c join pg_namespace n on n.oid = c.relnamespace,
       aclexplode(coalesce(c.relacl, acldefault((case when c.relkind = 'S' then 's' else 'r' end)::"char", c.relowner))) a
  union all
  select 'spalte ' || n.nspname || '.' || c.relname || '.' || at.attname, n.nspname, c.relowner, a.grantee,
         a.privilege_type
  from pg_attribute at join pg_class c on c.oid = at.attrelid join pg_namespace n on n.oid = c.relnamespace,
       aclexplode(at.attacl) a
  union all
  select 'funktion ' || p.oid::regprocedure, n.nspname, p.proowner, a.grantee, a.privilege_type
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace, aclexplode(coalesce(p.proacl, acldefault('f'::"char", p.proowner))) a
),
-- Geprüft: alle Rechte von ingest_worker (überall) und alle Rechte auf pgmq-Objekte (außer denen des Eigentümers)
ist as (
  select obj || ' ' || case when grantee = 0 then 'PUBLIC' else grantee::regrole::text end || ' ' || privilege_type
    as recht
  from acl
  where grantee <> owner and (schema = 'pgmq' or grantee = to_regrole('ingest_worker'))
  union
  select 'mitglied ' || m.member::regrole || ' in ' || m.roleid::regrole || ' admin=' || m.admin_option
         || ' inherit=' || m.inherit_option || ' set=' || m.set_option
  from pg_auth_members m
  where m.roleid = to_regrole('ingest_worker') or m.member = to_regrole('ingest_worker')
),
soll (recht) as (values
  ('schema public ingest_worker USAGE'),
  ('schema extensions ingest_worker USAGE'),
  ('schema pgmq ingest_worker USAGE'),
  ('spalte public.sources.id ingest_worker SELECT'),
  ('spalte public.sources.notebook_id ingest_worker SELECT'),
  ('spalte public.sources.owner_id ingest_worker SELECT'),
  ('spalte public.sources.mime_type ingest_worker SELECT'),
  ('spalte public.sources.size_bytes ingest_worker SELECT'),
  ('spalte public.sources.content_sha256 ingest_worker SELECT'),
  ('spalte public.sources.status ingest_worker SELECT'),
  ('spalte public.sources.status ingest_worker UPDATE'),
  ('spalte public.sources.error ingest_worker UPDATE'),
  ('spalte public.sources.updated_at ingest_worker UPDATE'),
  ('spalte public.chunks.id ingest_worker SELECT'),
  ('spalte public.chunks.source_id ingest_worker SELECT'),
  ('relation public.chunks ingest_worker INSERT'),
  ('relation public.chunks ingest_worker DELETE'),
  -- Präsentationen (ADR 0011): Status und Ergebnis schreiben; Abschnitte nur über die Funktion
  ('spalte public.presentations.id ingest_worker SELECT'),
  ('spalte public.presentations.status ingest_worker SELECT'),
  ('spalte public.presentations.status ingest_worker UPDATE'),
  ('spalte public.presentations.error ingest_worker UPDATE'),
  ('spalte public.presentations.titel ingest_worker UPDATE'),
  ('spalte public.presentations.folien ingest_worker UPDATE'),
  ('spalte public.presentations.quellen ingest_worker UPDATE'),
  ('spalte public.presentations.updated_at ingest_worker UPDATE'),
  ('funktion public.praesentation_abschnitte(uuid,integer) ingest_worker EXECUTE'),
  ('relation pgmq.q_ingest ingest_worker SELECT'),
  ('relation pgmq.q_ingest ingest_worker DELETE'),
  ('spalte pgmq.q_ingest.vt ingest_worker UPDATE'),
  ('spalte pgmq.q_ingest.read_ct ingest_worker UPDATE'),
  ('relation pgmq.a_ingest ingest_worker SELECT'),
  ('relation pgmq.a_ingest ingest_worker INSERT'),
  ('relation pgmq.q_praesentation ingest_worker SELECT'),
  ('relation pgmq.q_praesentation ingest_worker DELETE'),
  ('spalte pgmq.q_praesentation.vt ingest_worker UPDATE'),
  ('spalte pgmq.q_praesentation.read_ct ingest_worker UPDATE'),
  ('relation pgmq.a_praesentation ingest_worker SELECT'),
  ('relation pgmq.a_praesentation ingest_worker INSERT'),
  ('funktion pgmq.read(text,integer,integer,jsonb) ingest_worker EXECUTE'),
  ('funktion pgmq.set_vt(text,bigint,integer) ingest_worker EXECUTE'),
  ('funktion pgmq.archive(text,bigint) ingest_worker EXECUTE'),
  ('funktion pgmq.format_table_name(text,text) ingest_worker EXECUTE'),
  ('funktion pgmq.validate_queue_name(text) ingest_worker EXECUTE'),
  -- pgmq gibt Monitoring nur Leserechte
  ('schema pgmq pg_monitor USAGE'),
  ('relation pgmq.meta pg_monitor SELECT'),
  ('relation pgmq.q_ingest pg_monitor SELECT'),
  ('relation pgmq.a_ingest pg_monitor SELECT'),
  ('relation pgmq.q_ingest_msg_id_seq pg_monitor SELECT'),
  ('relation pgmq.q_praesentation pg_monitor SELECT'),
  ('relation pgmq.a_praesentation pg_monitor SELECT'),
  ('relation pgmq.q_praesentation_msg_id_seq pg_monitor SELECT'),
  -- postgres darf zum Testen in die Rolle wechseln, erbt aber nichts; die Admin-Mitgliedschaft entsteht beim Anlegen
  ('mitglied postgres in ingest_worker admin=true inherit=false set=false'),
  ('mitglied postgres in ingest_worker admin=false inherit=false set=true')
)
select 'unerwartet: ' || recht from (select recht from ist except select recht from soll) x
union all
select 'fehlt: ' || recht from (select recht from soll except select recht from ist) x
union all
select 'Bucket sources fehlt, ist öffentlich oder hat andere Grenzen' where not exists (
  select 1 from storage.buckets
  where id = 'sources' and not public and file_size_limit = 20 * 1024 * 1024
    and allowed_mime_types::text[] @> array['application/pdf', 'text/plain', 'text/markdown']
    and allowed_mime_types::text[] <@ array['application/pdf', 'text/plain', 'text/markdown']
)
union all
select 'Rolle ingest_worker fehlt' where not exists (select 1 from pg_roles where rolname = 'ingest_worker')
union all
select 'Rolle ingest_worker hat erhöhte Rechte' from pg_roles
where rolname = 'ingest_worker'
  and (rolsuper or rolbypassrls or rolcreaterole or rolcreatedb or rolreplication or rolinherit)
order by 1;
