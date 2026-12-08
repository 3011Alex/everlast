# syntax=docker/dockerfile:1
# Image der Web-App. Build-Kontext ist der Repo-Root (pnpm-Workspace): docker build -f apps/web/Dockerfile .
# Basis-Images per Digest gepinnt, direkt im FROM (so kann Dependabot sie aktualisieren).

FROM node:26-trixie-slim@sha256:0266f6c9d930c7e62881a56f737231ea23fc02b0e96703da0784a09032f71389 AS build
ENV NEXT_TELEMETRY_DISABLED=1
WORKDIR /repo
# Node 26 bringt kein corepack mehr mit; Version wie in package.json (packageManager)
RUN npm install --global --ignore-scripts pnpm@12.26.0
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml ./
COPY apps/web/package.json apps/web/
COPY packages/sentry/package.json packages/sentry/
RUN pnpm install --frozen-lockfile --filter @everlast/web...
COPY packages/sentry packages/sentry
COPY apps/web apps/web
RUN pnpm --filter @everlast/web build

# Laufzeit: distroless (keine Shell, kein Paketmanager), Nutzer nonroot; Dateien gehören root und sind nur lesbar
FROM gcr.io/distroless/nodejs26-debian13@sha256:f85ef9442fcc1358b379e2dd37e1514e08f02cf3df92bb3f87be946c05507b0b
ARG REVISION=unbekannt
LABEL org.opencontainers.image.source="https://github.com/3011Alex/everlast" \
      org.opencontainers.image.revision="${REVISION}"
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 PORT=3000 HOSTNAME=0.0.0.0
WORKDIR /app
COPY --from=build /repo/apps/web/.next/standalone ./
COPY --from=build /repo/apps/web/.next/static ./apps/web/.next/static
COPY --from=build /repo/apps/web/public ./apps/web/public
USER nonroot
EXPOSE 3000
HEALTHCHECK --interval=5s --timeout=3s --start-period=20s --start-interval=1s --retries=3 \
  CMD ["/nodejs/bin/node", "-e", "fetch('http://127.0.0.1:3000/api/health').then(r => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
CMD ["apps/web/server.js"]
