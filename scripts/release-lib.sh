# Gemeinsame Funktionen für release.sh, rollback.sh, smoke.sh und e2e.sh (wird per source eingebunden).

LIVE=infra/live/local
STAND="$LIVE/release.auto.tfvars.json" # gitignored; damit `make up` den Release-Stand nicht zurückdreht
# Caddy lauscht auf 127.0.0.1:8080 (nicht 80: kein Konflikt mit lokalen Webservern wie IIS unter Windows).
# Anderer Port nur für smoke.sh gegen den nachgebauten Live-Aufbau (scripts/live-test.sh).
HTTP_PORT=${HTTP_PORT:-8080}

schritt() { echo "── $*"; }
fehler() { echo "FEHLER: $1" >&2; exit "${2:-1}"; }

# Signierte Images (ADR 0002): release.yml baut, prüft (Trivy) und signiert sie auf main – hier wird nur geprüft.
# Lokal wird nie signiert: Keyless-Signaturen tragen die Identität ins öffentliche Rekor-Log.
REGISTRY=ghcr.io/3011alex
TAG_UNSIGNIERT=e2e-unsigniert # absichtlich nie signiert – Negativtest des Gates (e2e.sh)
# release.yml setzt die Identität des eigenen Laufs (auf main genau dieser Wert)
SIGNATUR_IDENTITAET="${SIGNATUR_IDENTITAET:-https://github.com/3011Alex/everlast/.github/workflows/release.yml@refs/heads/main}"
SIGNATUR_AUSSTELLER=https://token.actions.githubusercontent.com

# Gilt nur, wenn release.yml auf main für genau diesen Commit eine SBOM-Attestation signiert hat.
# $1 = repo@sha256:…, $2 = Commit-SHA
# Bei Ablehnung die letzten Zeilen von cosign auf stderr – „nicht signiert“ und „Netz/Anmeldung“ sehen sonst gleich aus.
signatur_pruefen() {
  command -v cosign >/dev/null || { echo "FEHLER: cosign fehlt (mise install)" >&2; return 1; }
  local ausgabe
  ausgabe=$(cosign verify-attestation --type cyclonedx \
    --certificate-identity "$SIGNATUR_IDENTITAET" --certificate-oidc-issuer "$SIGNATUR_AUSSTELLER" \
    --certificate-github-workflow-sha "$2" "$1" 2>&1 >/dev/null) && return 0
  tail -3 <<<"$ausgabe" | sed 's/^/   cosign: /' >&2
  return 1
}

# Gate Signatur: Image aus GHCR holen, auf seinen Digest festlegen, Signatur prüfen; gibt repo@sha256:… aus.
# Nur diese unveränderliche Referenz kommt in den Release-Stand – ein Tag ließe sich nach der Prüfung umbiegen.
# $1 = web|worker, $2 = Tag, $3 = Commit, für den das Image signiert sein muss. Exit 8 bei jedem Fehler.
ghcr_image() {
  local repo="$REGISTRY/everlast-$1" ref
  docker pull -q "$repo:$2" >/dev/null 2>&1 \
    || fehler "Image $repo:$2 nicht abrufbar – release.yml für diesen Commit gelaufen? Paket öffentlich oder docker login ghcr.io?" 8
  ref=$(docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$repo:$2" | grep "^$repo@sha256:" | head -1)
  [ -n "$ref" ] || fehler "kein Registry-Digest für $repo:$2" 8
  signatur_pruefen "$ref" "$3" \
    || fehler "Gate Signatur – $ref ist nicht von release.yml auf main für Commit $3 signiert" 8
  echo "$ref"
}

# curl auf *.localhost über 127.0.0.1 – unabhängig davon, ob das System *.localhost auflöst
curl_lokal() { curl --connect-to "::127.0.0.1:$HTTP_PORT" "$@"; }

stand_lesen() { if [ -f "$STAND" ]; then cat "$STAND"; else echo '{"colors": {}}'; fi; }
# Atomar schreiben: erst Temp-Datei (gitignoriertes .runtime, selbes Dateisystem), dann umbenennen – ein Abbruch
# hinterlässt nie einen leeren oder kaputten Stand. Alles außer einem JSON-Objekt wird abgewiesen.
stand_schreiben() {
  [ "$(jq -r type <<<"$1" 2>/dev/null)" = object ] || { echo "FEHLER: ungültiger Release-Stand" >&2; return 1; }
  mkdir -p -m 700 "$LIVE/.runtime"
  jq . <<<"$1" >"$LIVE/.runtime/stand.tmp" && mv "$LIVE/.runtime/stand.tmp" "$STAND"
}

# Sprachmodell: Standard aus llm-standard.json (dieselbe Datei liest OpenTofu), überschrieben durch die
# gitignorierte llm.auto.tfvars.json (Fake in CI, eigener Server)
OLLAMA_URL=http://everlast-ollama:11434
llm_konfig() {
  if [ -f "$LIVE/llm.auto.tfvars.json" ]; then
    jq -s '.[0] * .[1]' "$LIVE/llm-standard.json" "$LIVE/llm.auto.tfvars.json"
  else
    cat "$LIVE/llm-standard.json"
  fi
}

# Umgebung der App: interne Supabase-URL (Docker-Netz der lokalen Supabase), öffentlicher Schlüssel, das
# Chat-Modell und (optional) die Sentry-DSN aus der gitignorierten sentry.auto.tfvars.json. Weil sie in der
# Farb-Umgebung stehen, läuft ein Wechsel blue/green durch Gate 2. Das Embedding-Modell setzt dagegen der Stack für
# beide Farben und den Worker gleich (EMBED_*).
app_env() {
  local sentry='{}'
  [ ! -f "$LIVE/sentry.auto.tfvars.json" ] || sentry=$(cat "$LIVE/sentry.auto.tfvars.json")
  eval "$(bash scripts/supabase-env.sh)"
  jq -n --arg key "$SUPABASE_PUBLISHABLE_KEY" --arg sha "$1" --argjson llm "$(llm_konfig)" --argjson s "$sentry" \
    '{SUPABASE_URL: "http://supabase_kong_everlast:8000", SUPABASE_PUBLISHABLE_KEY: $key, APP_VERSION: $sha,
      LLM_BASE_URL: $llm.llm_base_url, CHAT_MODEL: $llm.chat_model}
     + (if ($s.sentry_dsn // "") != "" then {SENTRY_DSN: $s.sentry_dsn} else {} end)'
}

# Plan erstellen, prüfen, anwenden. $1 = Farbe, deren Container unverändert bleiben MUSS – oder „alle“.
# So fasst ein Release nie versehentlich die aktive Farbe an (z. B. durch Provider-Diffs oder globale Werte).
# Caddy und das Netz dürfen nur neu entstehen (erster Start), nie ersetzt oder gelöscht werden – das wäre ein
# Ausfall; solche Änderungen gehören in ein bewusstes `make up`. Die Route der aktiven Farbe ändert sich nur beim
# Umschalten (geschützt = „alle“).
# Rückgabe: 0 ok, 10 Plan fehlgeschlagen, 11 Plan verletzt den Schutz, 12 apply fehlgeschlagen (z. B. Health)
anwenden() {
  local geschuetzt="$1" plan=.runtime/release.tfplan
  bash scripts/tofu.sh plan -input=false -out="$plan" >/dev/null || return 10
  if ! bash scripts/tofu.sh show -json "$plan" | jq -e --arg g "$geschuetzt" '
      [.resource_changes[]
       | select(
           (.type == "docker_container" and .name == "web" and ($g == "alle" or .index == $g)
             and .change.actions != ["no-op"])
           or ((.address | endswith("docker_container.caddy") or endswith("docker_network.stack")
                or (endswith("terraform_data.route[\"aktiv\"]") and $g != "alle"))
             and (.change.actions | index("delete"))))
      ] | length == 0' >/dev/null; then
    echo "FEHLER: Plan würde laufende Container oder die aktive Route ändern (geschützt: ${geschuetzt:-keine}, Caddy, Netz) – abgebrochen" >&2
    bash scripts/tofu.sh show "$plan" >&2 || true
    return 11
  fi
  bash scripts/tofu.sh apply -input=false "$plan" >/dev/null || return 12
}

# Vorprüfung vor Release und Rollback: Der Stack muss genau dem Release-Stand entsprechen (Plan leer). Sonst
# wiese der Stand evtl. die falsche Farbe als aktiv aus (z. B. nach einem abgebrochenen Release), oder Code-
# Änderungen an Modul/Caddy bzw. Drift würden mit dem Release ungeprüft die aktive Route ändern.
stack_unveraendert() {
  local rc=0 route soll ist
  bash scripts/tofu.sh plan -input=false -detailed-exitcode >/dev/null || rc=$?
  [ "$rc" = 0 ] || fehler "Stack weicht vom Release-Stand ab (Plan-Code $rc: Drift, geänderter Modul-/Caddy-Code oder abgebrochenes Release) – nichts geändert; siehe docs/runbooks/drift.md" 6
  # Die Routen-Dateien sieht der Plan nicht (sonst wäre er nach jedem Umschalten nicht leer): Inhalt selbst prüfen.
  # Zeigt eine von Hand geänderte Route auf die laut Stand inaktive Farbe, würde das Release genau die Farbe
  # ersetzen, die gerade den Verkehr bedient.
  for route in aktiv preview; do
    soll=$(stand_lesen | jq -r --arg r "$route" 'if $r == "aktiv" then .active_color else .preview_color end // ""')
    ist=$(cat "$LIVE/.runtime/caddy/$route" 2>/dev/null || echo "(fehlt)")
    [ "$ist" = "$soll" ] || fehler "Route „$route“ zeigt auf „$ist“, laut Release-Stand „$soll“ – nichts geändert; siehe docs/runbooks/drift.md" 6
  done
}

# Früheren Stand wiederherstellen – ebenfalls über die Schutzprüfung, nie per blindem apply.
# $1 = Stand, $2 = geschützte Farbe (wie bei anwenden), $3 = Code des gescheiterten anwenden: Bei 10/11 wurde nichts
# angewendet, dann genügt es, den Stand zurückzuschreiben.
zurueck_zu() {
  echo "→ stelle vorherigen Stand wieder her" >&2
  stand_schreiben "$1"
  case "${3:-}" in 10 | 11) return 0 ;; esac
  anwenden "$2" || echo "WARNUNG: Wiederherstellung nicht angewendet (Code $?) – Stand ist zurückgeschrieben, Container prüfen (docs/runbooks/drift.md)" >&2
}

# Health-Status eines Farb-Containers laut Docker (healthy, unhealthy, starting, fehlt)
gesundheit() { docker inspect -f '{{.State.Health.Status}}' "everlast-web-$1" 2>/dev/null || echo fehlt; }

# Prüft, dass notebook.localhost von der erwarteten Farbe beantwortet wird
farbe_pruefen() {
  local antwort
  antwort=$(curl_lokal -fsS --max-time 5 http://notebook.localhost/api/health) || fehler "notebook.localhost antwortet nicht"
  [ "$(jq -r .color <<<"$antwort")" = "$1" ] || fehler "notebook.localhost liefert $(jq -r .color <<<"$antwort") statt $1"
}
