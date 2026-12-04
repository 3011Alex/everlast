# ADR 0009 – Host-Hardening per Skript, geprüft an der Wirkung

- Status: angenommen
- Datum: 2026-12-04

## Kontext

Die Worker laufen in der Cloud auf EC2-Instanzen (Ubuntu 24.04, Modul `aws-worker`, nur geplant: ADR 0008). Der
Host soll gehärtet sein, und das soll sich belegen lassen, ohne dass es eine Instanz gibt.

## Entscheidung

**Ein Skript statt Golden Image.** `infra/hardening/harden.sh` läuft per cloud-init beim ersten Start (Einbindung mit
dem Modul `aws-worker`, Etappe 6c; dort startet der Worker nur, wenn Härtung und `pruefen.sh` durchgelaufen sind). Es ist
idempotent: Dateien schreibt es nur bei Abweichung, Laufzeitwerte (sysctl, Audit-Regeln, Firewall) setzt es bei jedem
Lauf. Ein zweiter Lauf behebt Drift und meldet `geändert: 0` (der Zähler erfasst Pakete, Dateien, Dienste,
Firewall und Konten; sysctl und Audit-Regeln setzt jeder Lauf ohnehin neu). Einen wiederkehrenden Lauf auf dem Host
gibt es nicht: Instanzen werden ersetzt, nicht nachgepflegt. Ein Golden Image (Packer) wäre der nächste Schritt,
sobald der Start zu lange dauert oder viele Instanzen kommen. Das Skript bliebe dann der Baustein des Images.

**Was es setzt:**
- **Zugang:**
  - Standard ist kein SSH. `ssh.socket` und `ssh.service` sind maskiert, der Zugriff läuft über SSM Session Manager.
  - Mit `SSH_ERLAUBT=1` nur Schlüssel, kein root, ufw-Rate-Limit auf Port 22, fail2ban.
- **Konten:**
  - root, `ubuntu` und `ssm-user` haben kein nutzbares Passwort. Damit bleibt auch sudo über die Gruppe `sudo` wirkungslos.
  - `ubuntu` und `ssm-user` sind in keiner Gruppe, die root gleichkommt (`docker`, `lxd`, `disk`).
  - Den sudo-Freibrief, den SSM-Agent und cloud-init für `ssm-user` bzw. `ubuntu` anlegen, entfernt das Skript. Die Datei des Agents (`/etc/sudoers.d/ssm-agent-users`) bleibt dabei mit nur einem Kommentar stehen, so beschreibt es die AWS-Doku. Verwaltung läuft über SSM Run Command (als root, jede Ausführung in CloudTrail). Eine Sitzung bleibt ohne root.
- **Netz:**
  - ufw verweigert eingehend alles.
  - Redirects und Source-Routing sind je Interface aus, auch für neue Interfaces wie die veth-Paare von Docker.
- **Kernel:** `kptr_restrict`, `dmesg_restrict`, `ptrace_scope`, kein unprivilegiertes BPF, keine Core-Dumps von setuid-Programmen (apport ist abgeschaltet, es setzte das beim Start zurück). Keine Werte, die ufw beim Start anders setzt.
- **Protokoll und Updates:**
  - auditd überwacht Konten, sudo, SSH-Konfiguration, Uhrzeit und Kernel-Module (b64 und b32).
  - unattended-upgrades läuft mit aktiven apt-Timern.

**Prüfung an der Wirkung, ohne Punktzahl.** `infra/hardening/pruefen.sh` liest die geltenden Werte:
- `sshd -T -C` (inklusive Match-Blöcke);
- die lauschenden Sockets (`ss`);
- `/proc` je Interface;
- `sudo -l` der Konten;
- `auditctl -l`.

Eine Lynis-Punktzahl hätte wenig Aussagekraft: Sie belohnt Dateien statt Wirkung.

**CI-Nachweis** (`infra.yml`, Job „Hardening“): je Modus ein frischer Ubuntu-24.04-Runner.
- Vor dem ersten Lauf wird die Ausgangslage von EC2 nachgestellt: `ssm-user` und `ubuntu` mit sudo-Freibrief, `ubuntu` mit Passwort und in `lxd`.
- Dann: härten → prüfen.
- Im SSH-Modus eine echte Anmeldung: Schlüssel klappt, root und Passwort werden abgewiesen.
- Drift erzeugen (sysctl, Audit-Regeln gelöscht, ufw aus, sudo-Freibrief zurück) → `pruefen.sh` muss rot sein → härten → neues Interface, `ufw reload` und apport-Start wie beim Boot → prüfen.
- Ein zweiter Lauf muss `geändert: 0` melden, Dateien, Firewall, Audit-Regeln und Dienste bleiben unverändert.

## Grenzen

- **Die Grenze nach außen ist die Security Group,** ufw ist die zweite Schicht. Ports, die per `docker run -p` veröffentlicht werden, umgehen ufw (DNAT). Der Worker veröffentlicht keine. `pruefen.sh` prüft deshalb lauschende Sockets statt ufw-Regeln.
- **Was der Runner nicht zeigt:**
  - Die Firewall von außen: loopback ist immer erlaubt, und von außen blockt ohnehin Azure.
  - Einen echten Neustart; `ufw reload` und der apport-Start stellen nur seine bekannten Effekte nach.
  - Den ersten Boot mit cloud-init, bei dem apt-daily die Sperren hält: Dafür wiederholt das Skript apt, bis zu etwa 20 Minuten.
  - Dass fail2ban einen Angreifer sperrt: Lokal ist 127.0.0.1 ausgenommen, geprüft wird nur das aktive Jail.
  - Das Zusammenspiel mit dem echten SSM-Agent. Dass er die geleerte sudoers-Datei nicht wieder füllt, folgt aus der AWS-Doku; belegt ist es hier nicht.
- **Container und Instanzrolle:** Die Zugangsdaten der Instanzrolle schützt IMDSv2 mit Hop-Limit 1 im Modul `aws-worker` (6c), nicht dieses Skript.
- **Kein Notzugang:** root und `ubuntu` haben kein Passwort, SSH ist standardmäßig aus. Fällt der SSM-Agent aus, hilft auch die serielle Konsole nicht; die Instanz wird ersetzt. Bei einer Auto Scaling Group ist das gewollt.
