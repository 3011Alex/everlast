-- Datenbank-Invarianten und der Ablauf des Ingest-Workers.
-- Die Zugriffstests für Nutzer laufen mit echten Tokens in tests/rls.
begin;
select plan(44);

-- ── Invarianten, die auch für künftige Objekte gelten ─────────────────────────────────────────
select is_empty(
  $$ select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind in ('r', 'p') and not c.relrowsecurity $$,
  'Alle Tabellen in public haben RLS aktiviert'
);
select is_empty(
  $$ select table_name, privilege_type from information_schema.role_table_grants
     where table_schema = 'public' and grantee = 'anon' $$,
  'anon hat keine Tabellenrechte in public'
);
select is_empty(
  $$ select table_name, column_name, privilege_type from information_schema.column_privileges
     where table_schema = 'public' and grantee = 'anon' $$,
  'anon hat keine Spaltenrechte in public'
);
select is_empty(
  $$ select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and has_function_privilege('anon', p.oid, 'execute') $$,
  'anon darf keine Funktion in public ausführen'
);
select is_empty(
  $$ select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.prosecdef
       and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute')) $$,
  'Keine SECURITY-DEFINER-Funktion in public ist für Nutzer ausführbar'
);
select is_empty(
  $$ select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public'
       and case when c.relkind = 'S' then has_sequence_privilege('anon', c.oid, 'usage') else false end $$,
  'anon hat keine Rechte auf Sequenzen in public'
);
select is_empty(
  $$ select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) cfg where cfg like 'search_path=%') $$,
  'Alle Funktionen in public setzen search_path'
);
select ok(not has_function_privilege('authenticated', 'public.enqueue_source(uuid,text,text)', 'execute'),
  'authenticated darf nicht einreihen');
select ok(has_function_privilege('service_role', 'public.enqueue_source(uuid,text,text)', 'execute'),
  'service_role darf einreihen');
select ok(not has_schema_privilege('authenticated', 'pgmq', 'usage'), 'authenticated hat keinen Zugriff auf pgmq');
select ok(not has_column_privilege('authenticated', 'public.sources', 'content_sha256', 'insert'),
  'Nutzer setzen die Prüfsumme nicht selbst');
select ok((select not public from storage.buckets where id = 'sources'), 'Bucket sources ist privat');

-- ── Rolle des Workers ──────────────────────────────────────────────────────────────────────────
-- Login (Passwort) setzt erst scripts/worker-passwort.sh lokal – hier nur, was in jedem Fall gelten muss
select ok((select not (rolsuper or rolcreaterole or rolcreatedb) from pg_roles where rolname = 'ingest_worker'),
  'ingest_worker ohne Superuser-, Rollen- und DB-Rechte');
select ok(not (select rolbypassrls from pg_roles where rolname = 'ingest_worker'), 'ingest_worker umgeht RLS nicht');

-- Testdaten (als postgres, Tabelleneigentümer); Queue leeren, damit der Test nur die eigene Nachricht sieht
delete from pgmq.q_ingest;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-00000000000a', 'a@test.local');
insert into public.notebooks (id, owner_id, title)
  values ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000000a', 'NB');
insert into public.sources (id, notebook_id, owner_id, title, storage_path, mime_type, size_bytes)
  values ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001',
          '00000000-0000-0000-0000-00000000000a', 'ungeprüft', '00000000-0000-0000-0000-00000000000a/u.pdf',
          'application/pdf', 10);

select throws_ok(
  $$ insert into public.sources (notebook_id, owner_id, title, storage_path, mime_type, size_bytes)
     values ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000000a', 'x',
             '00000000-0000-0000-0000-00000000000a/../00000000-0000-0000-0000-00000000000b/x.pdf', 'application/pdf', 10) $$,
  '23514', null, 'CHECK verhindert Pfad-Traversal in storage_path'
);
select throws_ok(
  $$ select public.enqueue_source('20000000-0000-0000-0000-000000000001', null, 'http://x') $$,
  'P0001', null, 'Ohne Prüfsumme wird nicht eingereiht'
);
select throws_ok(
  $$ select public.enqueue_source('20000000-0000-0000-0000-0000000000ff', repeat('a', 64), 'http://x') $$,
  'P0001', null, 'Unbekannte Quelle wird nicht eingereiht'
);
select throws_ok(
  $$ update public.sources set status = 'processing' where id = '20000000-0000-0000-0000-000000000001' $$,
  '23514', null, 'Ohne Prüfsumme verlässt eine Quelle den Status pending nicht'
);
select throws_ok(
  $$ select public.enqueue_source('20000000-0000-0000-0000-000000000001', 'keine-pruefsumme', 'http://x') $$,
  '23514', null, 'Ungültige Prüfsumme wird abgewiesen'
);
select lives_ok(
  $$ select public.enqueue_source('20000000-0000-0000-0000-000000000001', repeat('a', 64), 'http://signiert') $$,
  'Geprüfte Quelle wird eingereiht'
);
select is((select content_sha256 from public.sources where id = '20000000-0000-0000-0000-000000000001'),
  repeat('a', 64), 'Einreihen speichert die Prüfsumme');
select throws_ok(
  $$ select public.enqueue_source('20000000-0000-0000-0000-000000000001', repeat('b', 64), 'http://nochmal') $$,
  'P0001', null, 'Eine Quelle wird nur einmal eingereiht'
);

-- Ab hier als Worker: der komplette Ablauf einer Nachricht
set local role ingest_worker;
create temp table msg on commit drop as select * from pgmq.read('ingest', 30, 1);
select is((select message->>'source_id' from msg), '20000000-0000-0000-0000-000000000001', 'Worker liest die Nachricht');
select lives_ok($$ select pgmq.set_vt('ingest', (select msg_id from msg), 60) $$, 'Worker verlängert die Sichtbarkeit');
select throws_ok(
  $$ update pgmq.q_ingest set message = '{"source_id":"fremd","url":"http://evil"}' $$,
  '42501', null, 'Worker schreibt keine Nachrichteninhalte um'
);
select lives_ok(
  $$ update public.sources set status = 'processing', updated_at = now() where id = '20000000-0000-0000-0000-000000000001' $$,
  'Worker setzt den Status'
);
select lives_ok(
  $$ insert into public.chunks (source_id, notebook_id, owner_id, chunk_index, content, embedding)
     values ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001',
             '00000000-0000-0000-0000-00000000000a', 0, 'x', array_fill(0.1, array[1024])::extensions.vector) $$,
  'Worker schreibt Chunks'
);
select throws_ok(
  $$ insert into public.chunks (source_id, notebook_id, owner_id, chunk_index, content, embedding)
     values ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001',
             '00000000-0000-0000-0000-0000000000bb', 1, 'x', array_fill(0.1, array[1024])::extensions.vector) $$,
  '42501', null, 'Worker kann Chunks keinem fremden Besitzer zuordnen'
);
select lives_ok($$ delete from public.chunks where source_id = '20000000-0000-0000-0000-000000000001' $$,
  'Worker löscht die Chunks einer Quelle (idempotentes Ersetzen)');
select throws_ok($$ select content from public.chunks $$, '42501', null, 'Worker liest keine Chunk-Inhalte');
select throws_ok($$ select title, storage_path from public.sources $$, '42501', null, 'Worker liest keine Titel und Pfade');
select throws_ok(
  $$ update public.sources set storage_path = 'x' where id = '20000000-0000-0000-0000-000000000001' $$,
  '42501', null, 'Worker ändert keine Pfade'
);
select throws_ok(
  $$ update public.sources set status = 'pending' where id = '20000000-0000-0000-0000-000000000001' $$,
  '42501', null, 'Worker setzt keine Quelle zurück auf pending'
);
select ok((select pgmq.archive('ingest', (select msg_id from msg))), 'Worker archiviert die Nachricht');
select throws_ok($$ select pgmq.send('ingest', '{}'::jsonb) $$, '42501', null, 'Worker kann nichts einreihen');
select throws_ok($$ select pgmq.purge_queue('ingest') $$, '42501', null, 'Worker darf purge_queue nicht ausführen');
select throws_ok('select count(*) from public.notebooks', '42501', null, 'Worker liest keine Notebooks');
select throws_ok('select count(*) from public.messages', '42501', null, 'Worker liest keine Nachrichten');
reset role;

-- ── Retry (requeue_source): nur service_role, nur fehlgeschlagene Quellen, Prüfsumme bleibt ───────
select ok(not has_function_privilege('authenticated', 'public.requeue_source(uuid,text)', 'execute'),
  'authenticated darf nicht neu einreihen');
select ok(has_function_privilege('service_role', 'public.requeue_source(uuid,text)', 'execute'),
  'service_role darf neu einreihen');
select throws_ok(
  $$ select public.requeue_source('20000000-0000-0000-0000-000000000001', 'http://neu') $$,
  'P0001', null, 'Nicht fehlgeschlagene Quelle wird nicht neu eingereiht'
);
update public.sources set status = 'failed', error = 'Test' where id = '20000000-0000-0000-0000-000000000001';
select lives_ok($$ select public.requeue_source('20000000-0000-0000-0000-000000000001', 'http://neu') $$,
  'Fehlgeschlagene Quelle wird neu eingereiht');
select is(
  (select (status, error, content_sha256)::text from public.sources where id = '20000000-0000-0000-0000-000000000001'),
  (select ('pending', null::text, repeat('a', 64))::text),
  'Retry setzt pending, löscht den Fehler und behält die Prüfsumme'
);
select is((select message->>'url' from pgmq.q_ingest), 'http://neu', 'Retry reiht genau eine neue Nachricht ein');

select * from finish();
rollback;
