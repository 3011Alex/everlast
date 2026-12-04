# ADR 0004 – Releases: Blue/Green mit Gates, Canary als Option

- Status: angenommen
- Datum: 2026-12-03

## Kontext

Releases sollen ohne Ausfall laufen, vor dem Umschalten geprüft werden und sich in Sekunden zurücknehmen lassen.
Der lokale Stack ist IaC (OpenTofu, Docker-Provider); dieselbe Logik soll später auf Vercel bzw. AWS übertragbar sein.

## Entscheidung

**Blue/Green hinter Caddy, gesteuert über OpenTofu-Variablen.**

- Zwei Farben, je ein Container. Der Release-Stand (`colors`, `active_color`, `preview_color`) steht in einer
  gitignorierten `release.auto.tfvars.json`; ein späteres `make up` dreht ihn nicht zurück.
- Neue Versionen starten immer in der inaktiven Farbe. Vorab muss der Plan mit dem bisherigen Stand leer sein
  (kein Drift, kein geänderter Stack-Code, kein abgebrochenes Release) – sonst stimmt die Annahme „aktiv ist X“
  nicht. Vor jedem `apply` prüft `release.sh` am Plan (JSON), dass die aktive Farbe unverändert bleibt; beim
  Umschalten darf sich kein Container ändern. Änderungen am Stack selbst laufen bewusst über `make up`.
- **Gates:** Health (Supabase erreichbar, Schlüssel gültig) und Smoke-Test (Login, Schreiben, Lesen mit RLS) gegen
  die Preview. Scheitert eins, wird der vorherige Soll-Zustand wiederhergestellt – ebenfalls über die
  Plan-Prüfung; hat die Prüfung den Plan abgelehnt, wird nur der Stand zurückgeschrieben (nichts angewendet). Ab Etappe 5 kommt die
  Signaturprüfung des Images (cosign) als erstes Gate dazu.
- **Umschalten** per Caddy-Reload: Der Listener bleibt offen, laufende Requests der alten Konfiguration werden zu
  Ende bedient. Die Caddy-Doku sagt, dass offene Verbindungen nach `grace_period` (10 s) hart geschlossen
  werden; beobachtet mit Caddy 2.11.9 wird ein laufender Request auch danach noch beantwortet. e2e prüft das mit
  einem Upload über ~60 s, der nachweislich mehr als 12 s nach dem Umschalten endet.
- **Rollback** = zurückschalten; die alte Farbe läuft bis zum nächsten Release weiter.
- Die Datenbank wird nie zurückgedreht → Migrationen nach Expand/Contract (Runbook release.md).

**Nachweis in CI (`make e2e`):** zwei Releases und ein Rollback unter paralleler Last (4 Schleifen, mehrere tausend
Requests) mit 0 fehlgeschlagenen Requests und genau einem Farbwechsel je Schleife; ein langsamer Request über den
Umschaltmoment (länger als `grace_period`) wird vollständig beantwortet; aktive Farbe beim Release unverändert (Container-ID); Plan nach jedem Schritt leer; Drift
erkannt und behoben; Release mit falscher Konfiguration scheitert am Health-Gate; Vorprüfung und Plan-Schutz
lehnen einen falschen Stand bzw. eine Änderung der aktiven Farbe ab (Negativtests).

## Canary als Option

Canary leitet erst einen Teil des Verkehrs auf die neue Version und erhöht schrittweise. Möglich wäre:

- **Lokal:** Caddy `lb_policy weighted_round_robin` mit beiden Farben. Ohne Sticky Sessions wechselt ein Nutzer
  zwischen Versionen – bei Next.js führt das zu fehlenden JS-Chunks (ChunkLoadError). Nötig wären Cookie-basierte
  Stickiness (`lb_policy cookie`) und Next.js `deploymentId`.
- **Vercel:** Rolling Releases (prozentuale Verteilung mit Skew Protection). Das Pendant zu Blue/Green dort:
  `vercel deploy --prod --skip-domain` → Gates gegen die Deployment-URL → `vercel promote`; Rollback per Instant
  Rollback.
- **AWS:** gewichtete Target Groups am ALB bzw. CodeDeploy mit Canary-Konfiguration.

Wir bleiben bei Blue/Green: ein Nutzer sieht immer genau eine Version, das Gate ist binär und leicht zu prüfen, und
bei der aktuellen Nutzerzahl liefert ein Teil-Rollout kaum zusätzliche Aussagekraft. Canary lohnt sich, sobald
genug Verkehr da ist, um Fehlerraten pro Version statistisch zu vergleichen – dann mit Metriken als Gate.

## Konsequenzen

- Ressourcen für zwei Farben (lokal vernachlässigbar).
- **Version Skew** gibt es auch bei Blue/Green: Ein offener Browser fragt nach dem Umschalten evtl. alte Chunks an.
  Abhilfe bei Bedarf: Next.js `deploymentId` (lädt bei Versionswechsel neu) bzw. Skew Protection auf Vercel.
- Sessions überleben das Umschalten (Cookie mit Supabase-Token, unabhängig von der Farbe; `httpOnly`).
- Lokal hängen die App-Container im ganzen Docker-Netz der Supabase (erreichen also auch Postgres direkt), obwohl
  sie nur die API brauchen. In der Cloud sprechen sie nur die öffentliche API-URL an.
- Die Session erneuert `apps/web/proxy.js` (Next 16, ehemals Middleware) vor jeder Seite; der Smoke-Test markiert
  die Session als abgelaufen und prüft, dass das Cookie erneuert wird (Gate 2).
