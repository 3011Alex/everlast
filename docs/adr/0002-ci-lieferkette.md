# ADR 0002 – Lieferkette der CI: gepinnte Actions, Werkzeuge über mise

- Status: angenommen
- Datum: 2026-12-03

## Kontext

Im März 2026 wurde Trivy Ziel eines Lieferketten-Angriffs
([GHSA-69fq-xp46-6x23](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)):

- 76 von 77 Versions-Tags von `aquasecurity/trivy-action` und alle Tags von `setup-trivy` wurden per Force-Push auf
  Schadcode umgebogen. Wer per Tag referenzierte, führte in der CI einen Credential-Stealer aus.
- Über die reguläre Release-Pipeline erschien zusätzlich ein schadhaftes **Trivy-Binary v0.69.4** (später auch
  Container-Images). Prüfsummen und Signaturen hätten hier nicht geholfen – sie stammten aus derselben Pipeline.

## Entscheidung

- Jede Action wird per **voller Commit-SHA** referenziert (Tag als Kommentar). zizmor prüft online, dass SHA und
  Tag zusammenpassen und keine bekannt verwundbaren Actions genutzt werden.
- So wenige Drittanbieter-Actions wie möglich. Scanner und Werkzeuge kommen über **mise** mit fester Version und
  Lockfile (Prüfsummen und, wo vorhanden, Herkunftsnachweise je Plattform). mise selbst ist in CI ebenfalls auf eine
  Version festgelegt.
- **Neue Versionen nie sofort:** Dependabot hat einen Cooldown von 7 Tagen. Gegen ein schadhaftes Release aus der
  echten Pipeline schützt nur das: feste Version, Lockfile und Abwarten, bis ein Release sich bewährt hat.
- `permissions: {}` auf Workflow-Ebene, jeder Job bekommt nur die Rechte, die er braucht; `persist-credentials: false`.

## Konsequenzen

- Actions- und npm-Updates kommen als Dependabot-PRs und laufen durch dieselben Checks.
- Dependabot aktualisiert `mise.toml`/`mise.lock` nicht. Werkzeug-Updates laufen bewusst von Hand
  (`mise upgrade --bump` + `mise lock` in einem eigenen PR, frühestens eine Woche nach dem Release). Renovate
  könnte das automatisieren; wir bleiben bei einem Bot.
- Ein kompromittierter Tag eines Upstream-Projekts wirkt nicht automatisch in dieser CI.
