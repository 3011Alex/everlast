#!/usr/bin/env bash
# Nur in CI (release.yml): Image einer App (web|worker) für diesen Commit bauen, nach GHCR pushen und die
# unveränderliche Referenz (repo@sha256:…) nach ref-<app>.txt schreiben – die folgenden Jobs arbeiten nur damit.
# Lokal wird nie gepusht oder signiert (Keyless-Signaturen landen mit der Identität im öffentlichen Rekor-Log).
#   GHCR_TOKEN=… GITHUB_SHA=… GITHUB_ACTOR=… scripts/image-bauen.sh web
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-lib.sh
app="${1:?web oder worker}"
sha="${GITHUB_SHA:?}"
repo="$REGISTRY/everlast-$app"

printf %s "${GHCR_TOKEN:?}" | docker login ghcr.io -u "${GITHUB_ACTOR:?}" --password-stdin >/dev/null
# Ohne BuildKit-Attestationen: ein einfaches Manifest, dessen Digest genau das signierte Image bezeichnet
bauen() {
  docker build -q --provenance=false --sbom=false -f "apps/$app/Dockerfile" --build-arg REVISION="$1" -t "$2" . >/dev/null
  docker push -q "$2" >/dev/null
}

bauen "$sha" "$repo:$sha"
ref=$(docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$repo:$sha" | grep "^$repo@sha256:" | head -1 || true)
[ -n "$ref" ] || fehler "kein Registry-Digest für $repo:$sha"
echo "$ref" >"ref-$app.txt"
echo "$ref"

# Für den Negativtest des Release-Gates (e2e.sh): ein Image, das nie signiert wird. Anderer Digest durch eine andere
# REVISION – mit demselben Digest wäre es durch die Signatur des echten Images gedeckt.
if [ "$app" = web ]; then
  bauen unsigniert "$repo:$TAG_UNSIGNIERT"
fi
docker logout ghcr.io >/dev/null
