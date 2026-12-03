#!/usr/bin/env bash
# Einziger Einstieg für OpenTofu im lokalen Stack (Make, Release-Skripte, CI):
# Arbeitsverzeichnis, State-Passphrase und Provider-Initialisierung an einer Stelle.
#   scripts/tofu.sh plan | apply | destroy | output … (Argumente wie bei tofu)
set -euo pipefail
cd "$(dirname "$0")/.."
live=infra/live/local
mkdir -p "$live/.runtime" && chmod 700 "$live/.runtime"

# Passphrase einmalig zufällig erzeugen; geht sie verloren, ist der State unlesbar (Runbook drift.md)
passphrase="$live/.runtime/state-passphrase"
[ -s "$passphrase" ] || (umask 077 && openssl rand -hex 32 >"$passphrase")
TF_VAR_state_passphrase="$(cat "$passphrase")"
export TF_VAR_state_passphrase

# Lockfile nur lesen: Provider-Hashes sind committet (tofu providers lock … für mehrere Plattformen).
# Neu initialisieren, wenn noch nicht geschehen oder Lockfile bzw. Root-Konfiguration neuer sind (z. B. Update
# durch Dependabot, neues Modul).
if [ ! -d "$live/.terraform" ] || [ "$live/.terraform.lock.hcl" -nt "$live/.terraform" ] \
  || [ -n "$(find "$live" -maxdepth 1 -name '*.tf' -newer "$live/.terraform")" ]; then
  tofu -chdir="$live" init -input=false -lockfile=readonly >/dev/null
  touch "$live/.terraform"
fi
exec tofu -chdir="$live" "$@"
