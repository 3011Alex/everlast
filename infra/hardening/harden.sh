#!/usr/bin/env bash
# Grundhärtung eines Ubuntu-24.04-Hosts (Worker-Instanzen per cloud-init, Modul aws-worker). Idempotent: Dateien
# werden nur bei Abweichung geschrieben, Laufzeitwerte (sysctl, Audit-Regeln) bei jedem Lauf gesetzt – ein zweiter
# Lauf meldet „geändert: 0“ und behebt Drift. Prüfung der Wirkung: infra/hardening/pruefen.sh (CI, frischer Runner).
#
#   sudo infra/hardening/harden.sh                 # ohne SSH (Standard; Zugriff nur über SSM)
#   sudo SSH_ERLAUBT=1 infra/hardening/harden.sh   # SSH nur mit Schlüssel, Port 22 mit Rate-Limit, fail2ban
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "als root ausführen" >&2; exit 1; }
SSH_ERLAUBT="${SSH_ERLAUBT:-0}"
case "$SSH_ERLAUBT" in 0 | 1) ;; *) echo "SSH_ERLAUBT muss 0 oder 1 sein" >&2; exit 1 ;; esac
export DEBIAN_FRONTEND=noninteractive
geaendert=0

pakete=(ufw auditd unattended-upgrades)
[ "$SSH_ERLAUBT" = 1 ] && pakete+=(openssh-server fail2ban python3-systemd) # backend = systemd braucht python3-systemd
fehlend=()
for p in "${pakete[@]}"; do
  grep -q "install ok installed" <<<"$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null)" || fehlend+=("$p")
done
# Beim ersten Boot halten apt-daily bzw. unattended-upgrade oft die apt-Sperren. DPkg::Lock::Timeout wartet nur auf
# die dpkg-Sperre, nicht auf die der Paketlisten: deshalb wiederholen statt abbrechen (bis 10 Minuten).
apt_wiederholt() {
  local i
  for i in $(seq 60); do
    apt-get -o DPkg::Lock::Timeout=10 "$@" && return 0
    echo "apt-get $1 gescheitert (Sperre?), Versuch $i/60" >&2
    sleep 10
  done
  return 1
}
if [ "${#fehlend[@]}" -gt 0 ]; then
  apt_wiederholt update -q
  apt_wiederholt install -y -q --no-install-recommends "${fehlend[@]}"
  geaendert=$((geaendert + ${#fehlend[@]}))
fi

# Datei nur schreiben, wenn Inhalt oder Modus abweichen. Optional prüft ein Befehl die neue Datei vor dem Ersetzen
# ($3…, die Datei wird angehängt). Rückgabe 0 = geändert, 1 = unverändert; Schreibfehler brechen ab.
schreiben() { # $1 Pfad, $2 Modus, [$3… Prüfbefehl], Inhalt auf stdin
  local ziel="$1" modus="$2" neu
  shift 2
  neu=$(cat)
  if [ -f "$ziel" ] && [ "$(cat "$ziel")" = "$neu" ]; then
    [ "$(stat -c %a "$ziel")" = "$modus" ] && return 1
    chmod "$modus" "$ziel" || exit 1
  else
    { printf '%s\n' "$neu" >"$ziel.neu" && chmod "$modus" "$ziel.neu"; } || { echo "FEHLER: $ziel" >&2; exit 1; }
    if [ $# -gt 0 ] && ! "$@" "$ziel.neu"; then
      rm -f "$ziel.neu"
      echo "FEHLER: $ziel ungültig" >&2
      exit 1
    fi
    mv "$ziel.neu" "$ziel" || exit 1
  fi
  geaendert=$((geaendert + 1))
  return 0
}

# Dienst-Zustand setzen und Änderungen zählen
dienst() { # $1 enable|mask, Rest: Units
  local ziel="$1" u
  shift
  for u in "$@"; do
    case "$ziel" in
      enable) [ "$(systemctl is-enabled "$u" 2>/dev/null)" = enabled ] && systemctl is-active -q "$u" && continue
        systemctl unmask "$u" >/dev/null 2>&1 || true
        systemctl enable --now "$u" >/dev/null ;;
      mask) [ "$(systemctl is-enabled "$u" 2>/dev/null)" = masked ] && ! systemctl is-active -q "$u" && continue
        systemctl mask --now "$u" >/dev/null 2>&1 || true ;;
    esac
    geaendert=$((geaendert + 1))
  done
}

# ── SSH: nur Schlüssel, kein root, wenig Angriffsfläche ──────────────────────────────────────────
# Die Konfiguration gilt auch ohne SSH-Zugang, falls der Dienst später jemand einschaltet.
if [ -d /etc/ssh/sshd_config.d ]; then
  install -d -m 755 /run/sshd # fehlt, solange sshd nicht läuft – ohne ihn scheitert sshd -t
  if schreiben /etc/ssh/sshd_config.d/10-everlast.conf 644 <<'EOF'
# Verwaltet von infra/hardening/harden.sh
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AuthenticationMethods publickey
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
AllowAgentForwarding no
AllowTcpForwarding no
PermitTunnel no
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
  then
    # vor dem Neuladen: Eine ungültige Gesamtkonfiguration nimmt das Drop-in zurück, statt sshd auszusperren
    sshd -t || { rm -f /etc/ssh/sshd_config.d/10-everlast.conf; echo "FEHLER: sshd-Konfiguration ungültig" >&2; exit 1; }
    systemctl reload ssh 2>/dev/null || true
  fi
  sshd -t
fi
# Ubuntu 24.04 startet sshd per Socket-Aktivierung: ohne SSH-Zugang beide Units maskieren, sonst hielte ssh.socket
# Port 22 offen. Zugriff dann nur über SSM Session Manager.
if [ "$SSH_ERLAUBT" = 1 ]; then
  systemctl unmask ssh.service >/dev/null 2>&1 || true
  # Wer die Socket-Aktivierung abgeschaltet hat, behält ssh.service; sonst belegte der Socket Port 22 doppelt
  if systemctl is-active -q ssh.service && ! systemctl is-active -q ssh.socket; then dienst enable ssh.service; else dienst enable ssh.socket; fi
else
  dienst mask ssh.socket ssh.service
fi

# ── Konten: root gesperrt, kein Freibrief per sudo ───────────────────────────────────────────────
# Auch ubuntu und ssm-user ohne nutzbares Passwort: Dann bleibt sudo über die Gruppe „sudo“ (mit Passwort) wirkungslos.
for u in root ubuntu ssm-user; do
  id "$u" >/dev/null 2>&1 || continue
  if [ "$(passwd -S "$u" | cut -d' ' -f2)" != L ]; then
    passwd -l "$u" >/dev/null
    geaendert=$((geaendert + 1))
  fi
done
# Der SSM-Agent gibt ssm-user „NOPASSWD:ALL“, cloud-init dasselbe dem Konto ubuntu. Verwaltung läuft stattdessen
# über SSM Run Command (als root, jede Ausführung in CloudTrail); eine Sitzung als ssm-user bleibt ohne root.
# Die Datei des Agents bleibt mit nur einem Kommentar stehen, wie es die AWS-Doku zum Entzug der Rechte beschreibt –
# der Agent legt sie nur an, wenn sie fehlt.
schreiben /etc/sudoers.d/ssm-agent-users 440 visudo -cqf <<'EOF' || true
#User rules for ssm-user
EOF
if [ -e /etc/sudoers.d/90-cloud-init-users ]; then
  rm -f /etc/sudoers.d/90-cloud-init-users
  geaendert=$((geaendert + 1))
fi
# Gruppen, die root gleichkommen: docker (Socket), lxd (privilegierte Container), disk (Blockgeräte). cloud-init legt
# ubuntu u. a. in lxd an.
for u in ubuntu ssm-user; do
  id "$u" >/dev/null 2>&1 || continue
  for g in docker lxd disk; do
    if grep -qw "$g" <<<"$(id -nG "$u")"; then
      gpasswd -d "$u" "$g" >/dev/null
      geaendert=$((geaendert + 1))
    fi
  done
done

# ── Firewall: eingehend alles zu ─────────────────────────────────────────────────────────────────
# Grenze nach außen ist die Security Group; ufw ist die zweite Schicht. Mit „docker run -p“ veröffentlichte Ports
# umgehen ufw (DNAT) – der Worker veröffentlicht keine. pruefen.sh prüft deshalb die lauschenden Sockets.
ufw_vorher=$(ufw status verbose)
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
if [ "$SSH_ERLAUBT" = 1 ]; then ufw limit 22/tcp >/dev/null; else ufw delete limit 22/tcp >/dev/null 2>&1 || true; fi
ufw --force enable >/dev/null
[ "$(ufw status verbose)" = "$ufw_vorher" ] || geaendert=$((geaendert + 1))

if [ "$SSH_ERLAUBT" = 1 ]; then
  if schreiben /etc/fail2ban/jail.d/everlast.local 644 <<'EOF'
# Verwaltet von infra/hardening/harden.sh
[sshd]
enabled = true
backend = systemd
maxretry = 5
findtime = 10m
bantime = 1h
EOF
  then
    systemctl restart fail2ban
  fi
  dienst enable fail2ban
fi

# ── Sicherheitsupdates automatisch ───────────────────────────────────────────────────────────────
schreiben /etc/apt/apt.conf.d/20auto-upgrades 644 <<'EOF' || true
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
dienst enable apt-daily.timer apt-daily-upgrade.timer

# ── Kernel-Parameter ─────────────────────────────────────────────────────────────────────────────
# Werte je Interface: Für Redirects verknüpft der Kernel „all“ und das Interface per ODER, deshalb gelten sie per
# Glob für alle vorhandenen und per „default“ für neue (etwa die veth-Paare von Docker). rp_filter bleibt bei Ubuntus
# „loose“ (2): strikt bräche asymmetrisches Routing. ip_forward bleibt an, Docker braucht es. Keine Werte, die ufw
# beim Start aus /etc/ufw/sysctl.conf anders setzt (etwa log_martians = 0) – sonst entschiede die Boot-Reihenfolge.
schreiben /etc/sysctl.d/90-everlast.conf 644 <<'EOF' || true
# Verwaltet von infra/hardening/harden.sh
net.ipv4.conf.*.accept_redirects = 0
net.ipv6.conf.*.accept_redirects = 0
net.ipv4.conf.*.secure_redirects = 0
net.ipv4.conf.*.send_redirects = 0
net.ipv4.conf.*.accept_source_route = 0
net.ipv6.conf.*.accept_source_route = 0
net.ipv4.tcp_syncookies = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.yama.ptrace_scope = 1
kernel.unprivileged_bpf_disabled = 1
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
fs.suid_dumpable = 0
EOF
# apport setzt beim Start fs.suid_dumpable = 2 (Core-Dumps auch von setuid-Programmen): abschalten
if [ -n "$(systemctl list-unit-files --no-legend apport.service)" ]; then dienst mask apport.service; fi
# Bei jedem Lauf anwenden (behebt Drift); nur die eigene Datei, damit fremde Einträge keinen Abbruch auslösen
/usr/lib/systemd/systemd-sysctl /etc/sysctl.d/90-everlast.conf

# ── Audit: Änderungen an Identitäten, Rechten, SSH, Zeit und Kernel-Modulen ──────────────────────
# Ohne „-e 2“ (unveränderliche Regeln): sonst ließen sich Regeln nur per Neustart ändern, und ein zweiter Lauf
# schlüge fehl. Syscall-Regeln für b64 und b32, sonst umgingen 32-Bit-Aufrufe sie.
schreiben /etc/audit/rules.d/50-everlast.rules 640 <<'EOF' || true
# Verwaltet von infra/hardening/harden.sh
-w /etc/passwd -p wa -k identitaet
-w /etc/shadow -p wa -k identitaet
-w /etc/group -p wa -k identitaet
-w /etc/gshadow -p wa -k identitaet
-w /etc/sudoers -p wa -k rechte
-w /etc/sudoers.d/ -p wa -k rechte
-w /etc/ssh/sshd_config -p wa -k ssh
-w /etc/ssh/sshd_config.d/ -p wa -k ssh
-a always,exit -F arch=b64 -S adjtimex,settimeofday,clock_settime -k zeit
-a always,exit -F arch=b32 -S adjtimex,settimeofday,clock_settime -k zeit
-a always,exit -F arch=b64 -S init_module,finit_module,delete_module -k module
-a always,exit -F arch=b32 -S init_module,finit_module,delete_module -k module
EOF
dienst enable auditd
augenrules --load >/dev/null # bei jedem Lauf: lädt die Regeln neu (beginnen mit -D), behebt Drift

echo "ok – Host gehärtet (SSH: $([ "$SSH_ERLAUBT" = 1 ] && echo 'nur Schlüssel' || echo 'aus')), geändert: $geaendert"
