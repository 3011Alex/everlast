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

## Nachtrag (Etappe 5): signierte Images

**Entscheidung.** `release.yml` baut auf `main` die Images, prüft sie, signiert sie und released genau diese Images
Ende zu Ende. Jeder Schritt ist ein eigener Job mit eigenen Rechten:

| Job | Rechte | Aufgabe |
|---|---|---|
| bauen | `packages: write` | `docker build` → GHCR, Digest nach `ref-<app>.txt` |
| prüfen | `packages: read` | Trivy-Gate (HIGH/CRITICAL mit verfügbarem Fix brechen ab), SBOM (CycloneDX) |
| signieren | `packages: write`, `id-token: write` | `cosign attest --type cyclonedx` – keyless über GitHub-OIDC, Eintrag im öffentlichen Rekor-Log |
| e2e | `packages: read` | `scripts/e2e.sh` mit `QUELLE=ghcr`: das Release prüft die Signatur, bevor es ein Image startet |

- Zwischen den Jobs reisen nur Digests (`repo@sha256:…`), nie Tags – ein Tag ließe sich zwischen Prüfen und
  Signieren umbiegen. Der Scanner läuft nie in einem Job, der signieren darf.
- **Eine** signierte Aussage je Image: die SBOM-Attestation. Das Release-Gate (`signatur_pruefen` in
  `scripts/release-lib.sh`) verlangt genau diesen Typ, die Identität `release.yml@refs/heads/main`, den
  GitHub-Aussteller und **den Commit, der released wird**. Ein separates `cosign sign` entfällt: Unter cosign 3
  akzeptiert `cosign verify` jedes Bundle derselben Identität – die Prüfung auf den Typ ist die schärfere.
- Der Release-Stand und OpenTofu bekommen nur `repo@sha256:…`; was geprüft wurde, ist auch das, was läuft.
- **Lokal wird nie signiert.** Keyless-Signaturen schreiben die Identität (bei Personen die E-Mail-Adresse)
  dauerhaft ins öffentliche Rekor-Log. Lokal wird nur geprüft (`make release QUELLE=ghcr`).
- Auf `main` läuft die Ende-zu-Ende-Strecke nur noch in `release.yml` (signierte Images); in Pull Requests
  weiterhin in `ci.yml` mit lokal gebauten Images.

**Was die Signatur nicht leistet.** Sie belegt die Herkunft (dieser Workflow, dieser Commit), nicht die
Unbedenklichkeit. Gegen eine kompromittierte Abhängigkeit oder ein kompromittiertes Werkzeug im Build (siehe
Trivy-Vorfall oben) hilft sie nicht – dagegen helfen gepinnte Versionen, der Cooldown und das Trivy-Gate *vor*
dem Signieren.

**Ausblick.** SLSA-Build-Provenance (`actions/attest-build-provenance`) als zweite Aussage; die Prüfung
beim Start ist für den Worker-Host umgesetzt (`cosign verify-attestation` beim Boot, ADR 0010, ohne Commit-Bindung);
bei Kubernetes wäre es eine Admission-Policy.
