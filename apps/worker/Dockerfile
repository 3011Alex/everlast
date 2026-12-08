# syntax=docker/dockerfile:1
# Image des Ingest-Workers. Build-Kontext ist der Repo-Root (pnpm-Workspace): docker build -f apps/worker/Dockerfile .
# Basis-Images per Digest gepinnt, direkt im FROM (so kann Dependabot sie aktualisieren).

FROM node:26-trixie-slim@sha256:0266f6c9d930c7e62881a56f737231ea23fc02b0e96703da0784a09032f71389 AS build
WORKDIR /repo
RUN npm install --global --ignore-scripts pnpm@12.26.0
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml ./
COPY packages/sentry packages/sentry
COPY apps/worker apps/worker
# Nur Laufzeit-Abhängigkeiten, als eigenständiges Verzeichnis ohne Workspace-Symlinks
RUN pnpm --filter @everlast/worker deploy --prod /out

# Laufzeit: distroless (keine Shell, kein Paketmanager), Nutzer nonroot; Dateien gehören root und sind nur lesbar
FROM gcr.io/distroless/nodejs26-debian13@sha256:f85ef9442fcc1358b379e2dd37e1514e08f02cf3df92bb3f87be946c05507b0b
ARG REVISION=unbekannt
LABEL org.opencontainers.image.source="https://github.com/3011Alex/everlast" \
      org.opencontainers.image.revision="${REVISION}"
# Version auch zur Laufzeit (Release in Fehlerberichten)
ENV NODE_ENV=production APP_VERSION=${REVISION}
WORKDIR /app
COPY --from=build /out ./
USER nonroot
# Lebenszeichen: haupt.js schreibt alle 10 s /tmp/herzschlag (tmpfs); älter als 30 s = hängt
HEALTHCHECK --interval=10s --timeout=3s --start-period=10s --retries=3 \
  CMD ["/nodejs/bin/node", "-e", "process.exit(Date.now() - require('fs').statSync('/tmp/herzschlag').mtimeMs < 30000 ? 0 : 1)"]
CMD ["src/haupt.js"]
