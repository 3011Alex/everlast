#!/usr/bin/env bash
# Migrationen sind nach dem Merge unveränderlich: Eine angewendete Migration nachträglich zu ändern führt zu
# Drift zwischen Umgebungen. Korrekturen sind immer eine NEUE Migration (Forward-Fix).
#   scripts/migrations-append-only.sh <basis-ref>
set -euo pipefail
basis="${1:?Basis-Ref angeben, z. B. origin/main}"
mb=$(git merge-base "$basis" HEAD) # bricht ab, wenn es keine gemeinsame Basis gibt

geaendert=$(git diff --name-status --no-renames "$mb" HEAD -- supabase/migrations | grep -v '^A' || true)
if [ -n "$geaendert" ]; then
  echo "FEHLER: bestehende Migrationen wurden geändert oder gelöscht:"
  echo "$geaendert" | sed 's/^/    /'
  exit 1
fi

# Die Version ist der Zeitstempel vor dem ersten '_'. Neue Versionen müssen echt größer sein als die neueste
# auf der Basis – gleiche Versionen kollidieren in der Migrations-Historie der Datenbank.
version() { basename "$1" | cut -d_ -f1; }
letzte=""
for f in $(git ls-tree --name-only "$mb" supabase/migrations/); do
  v=$(version "$f"); [[ "$v" > "$letzte" ]] && letzte="$v"
done
for f in $(git diff --name-only --diff-filter=A "$mb" HEAD -- supabase/migrations); do
  v=$(version "$f")
  if [[ ! "$v" =~ ^[0-9]{14}$ ]]; then echo "FEHLER: $f hat keine gültige Version (14 Ziffern)"; exit 1; fi
  if [[ -n "$letzte" && ! "$v" > "$letzte" ]]; then
    echo "FEHLER: $f (Version $v) ist nicht neuer als die neueste Migration auf der Basis ($letzte)"; exit 1
  fi
done
echo "ok – Migrationen nur ergänzt"
