#!/usr/bin/env bash
# Plan eines Cloud-Roots OHNE Konto: Dummy-Zugangsdaten, lokaler leerer State, Beispielwerte aus beispiel.tfvars.
# Läuft auf einer Kopie von infra/ in einem temporären Verzeichnis – der Arbeitsbaum (und ein echtes Backend dort)
# bleibt unberührt, auch wenn der Lauf hart abbricht. Zeigt, was ein erster Apply anlegen würde, und dass die Konfiguration plant –
# nicht, ob sie gegen echte Konten funktioniert. Kein Netzzugriff auf AWS/Cloudflare/Vercel/Supabase.
#   scripts/cloud-plan.sh management       → Plan als Text auf stdout
set -euo pipefail
cd "$(dirname "$0")/.."
root="infra/live/${1:?Root angeben, z. B. management}"
[ -d "$root" ] && [ "$1" != local ] || { echo "FEHLER: kein Cloud-Root: $root" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tar --exclude=.terraform --exclude='*.tfstate*' --exclude='*.auto.tfvars*' -cf - infra | tar -xf - -C "$tmp"
src="$root"
root="$tmp/$root"
override="$root/ci_override.tf"
export TF_DATA_DIR="$tmp/data" # nie ein vorhandenes (z. B. global gesetztes) Datenverzeichnis mitbenutzen

{
  echo '# Erzeugt von scripts/cloud-plan.sh – nur für den Plan ohne Konto, nie committen'
  echo 'terraform {'
  echo '  backend "local" {'
  echo "    path = \"$tmp/terraform.tfstate\""
  echo '  }'
  echo '}'
  # Nur Provider überschreiben, die der Root nutzt (ein Override ohne Basis-Block ist ein Fehler)
  if grep -q 'provider "aws"' "$src"/*.tf; then
    cat <<'EOF'
provider "aws" {
  access_key                  = "dummy"
  secret_key                  = "dummy"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}
EOF
  fi
  if grep -q 'provider "cloudflare"' "$src"/*.tf; then
    echo 'provider "cloudflare" { api_token = "0000000000000000000000000000000000000000" }'
  fi
  if grep -q 'provider "vercel"' "$src"/*.tf; then
    echo 'provider "vercel" { api_token = "000000000000000000000000" }'
  fi
  if grep -q 'provider "supabase"' "$src"/*.tf; then
    # Format wie ein echtes Token (sbp_ + 40 Zeichen), zur Laufzeit gebaut: Kein tokenähnlicher String im Repo
    echo "provider \"supabase\" { access_token = \"sbp_$(printf '0%.0s' $(seq 40))\" }"
  fi
} >"$override"

vars=()
[ ! -f "$root/beispiel.tfvars" ] || vars=(-var-file=beispiel.tfvars)
tofu -chdir="$root" init -input=false -lockfile=readonly >/dev/null
tofu -chdir="$root" plan -input=false -lock=false -no-color ${vars[@]+"${vars[@]}"} -out="$tmp/plan" >/dev/null
tofu -chdir="$root" show -no-color "$tmp/plan"
