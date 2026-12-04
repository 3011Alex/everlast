#!/usr/bin/env bash
# Nur in CI (infra.yml, Jobs apply-plan und apply): einen Cloud-Root mit der Apply-Rolle planen bzw. anwenden.
# Vorbereitet für echte Konten, in diesem Projekt nie ausgeführt (ADR 0008).
#   cloud-apply.sh plan    → Plan in die Job-Zusammenfassung, Digest nach $GITHUB_OUTPUT (digest=…)
#   cloud-apply.sh apply   → plant neu; nur wenn der Plan dem freigegebenen gleicht (DIGEST), wird er angewendet
# Umgebung: ROOT, AWS_ROLE_ARN, TFVARS_<ROOT> (Inhalt der tfvars, Environment-Secret), im apply-Modus DIGEST.
# Das Repo ist öffentlich und damit auch Logs und Job-Zusammenfassungen. Deshalb: Die Zusammenfassung nennt je
# Änderung nur Aktion, Adresse und die Namen geänderter Attribute; die Ausgabe von plan/apply wird verworfen bzw.
# auf Abschluss- und Fehlerzeilen gefiltert. Fehlermeldungen können trotzdem Werte enthalten (ADR 0008).
set -euo pipefail
cd "$(dirname "$0")/.."
modus="${1:?plan oder apply}"
case "${ROOT:?}" in bootstrap | management | log-archive) ;; *) echo "FEHLER: unbekannter Root $ROOT" >&2; exit 1 ;; esac
dir="infra/live/$ROOT"

# Zugangsdaten einmal holen (1 h gültig). Das OIDC-Token selbst läuft nach wenigen Minuten ab – init, plan und
# apply einzeln damit zu tauschen, könnte mitten im Lauf scheitern.
token=$(curl -fsS -H "Authorization: Bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
  "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=sts.amazonaws.com" | jq -er .value)
zugang=$(aws sts assume-role-with-web-identity --region eu-central-1 --role-arn "${AWS_ROLE_ARN:?}" \
  --role-session-name "github-$GITHUB_RUN_ID" --web-identity-token "$token" --duration-seconds 3600 \
  --query Credentials --output json)
AWS_ACCESS_KEY_ID=$(jq -er .AccessKeyId <<<"$zugang")
AWS_SECRET_ACCESS_KEY=$(jq -er .SecretAccessKey <<<"$zugang")
AWS_SESSION_TOKEN=$(jq -er .SessionToken <<<"$zugang")
echo "::add-mask::$AWS_SECRET_ACCESS_KEY"
echo "::add-mask::$AWS_SESSION_TOKEN"
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

# Werte des Roots aus dem Environment-Secret (z. B. TFVARS_LOG_ARCHIVE) – im Repo stehen nur Beispielwerte
var="TFVARS_$(tr 'a-z-' 'A-Z_' <<<"$ROOT")"
printf '%s\n' "${!var:-}" >"$dir/ci.auto.tfvars"

tofu -chdir="$dir" init -input=false -lockfile=readonly >/dev/null
tofu -chdir="$dir" plan -input=false -out=tfplan >/dev/null
plan_json=$(tofu -chdir="$dir" show -json tfplan)
digest=$(jq -Sc .resource_changes <<<"$plan_json" | sha256sum | cut -d' ' -f1)

case "$modus" in
  plan)
    {
      echo "### Plan für \`infra/live/$ROOT\` – vor der Freigabe des Apply-Jobs prüfen"
      echo 'Aktion, Adresse und geänderte Attribute – ohne Werte (öffentliches Repo, ADR 0008).'
      echo '```'
      jq -r '.resource_changes[] | select(.change.actions != ["no-op"]) | .change as $c
        | "\($c.actions | join("+"))\t\(.address)\t"
          + if $c.before == null then "(neu)"
            elif $c.after == null then "(entfernt)"
            else [($c.after | keys[]) as $k
                  | select($c.before[$k] != $c.after[$k] or ($c.after_unknown[$k] // false) != false) | $k]
                 | join(", ")
            end' <<<"$plan_json"
      echo '```'
      echo "Digest: \`$digest\`"
    } >>"$GITHUB_STEP_SUMMARY"
    echo "digest=$digest" >>"$GITHUB_OUTPUT"
    ;;
  apply)
    [ "$digest" = "${DIGEST:?}" ] || { echo "FEHLER: Plan weicht vom freigegebenen ab ($digest ≠ $DIGEST) – nichts angewendet" >&2; exit 1; }
    # stdout (je Ressource IDs/ARNs) verworfen bis auf die Abschlusszeile; Diagnosen kommen über stderr
    tofu -chdir="$dir" apply -input=false -no-color tfplan | grep -E '^Apply complete' || {
      echo "FEHLER: Apply gescheitert – Details siehe oben (stderr)" >&2; exit 1; }
    ;;
  *) echo "FEHLER: plan oder apply" >&2; exit 1 ;;
esac
