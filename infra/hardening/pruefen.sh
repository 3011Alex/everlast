#!/usr/bin/env bash
# Prüft die Härtung (infra/hardening/harden.sh) an wirksamen Werten, nicht an Konfigurationsdateien und ohne
# Punktzahl: sshd -T zeigt die geltende SSH-Konfiguration, ss die tatsächlich lauschenden Sockets, /proc die
# Kernel-Werte je Interface, sudo -l die Rechte der Konten.
#   sudo infra/hardening/pruefen.sh           sudo SSH_ERLAUBT=1 infra/hardening/pruefen.sh
set -uo pipefail
[ "$(id -u)" = 0 ] || { echo "als root ausführen" >&2; exit 1; }
SSH_ERLAUBT="${SSH_ERLAUBT:-0}"
case "$SSH_ERLAUBT" in 0 | 1) ;; *) echo "SSH_ERLAUBT muss 0 oder 1 sein" >&2; exit 1 ;; esac
fehler=0
pruefe() { # $1 Beschreibung, Rest: Befehl
  local text="$1"
  shift
  if "$@" >/dev/null 2>&1; then echo "ok    $text"; else echo "FEHLT $text"; fehler=$((fehler + 1)); fi
}

# ── SSH ──────────────────────────────────────────────────────────────────────────────────────────
if command -v sshd >/dev/null; then
  install -d -m 755 /run/sshd # sshd -T braucht das Verzeichnis auch bei abgeschaltetem Dienst
  # -C wertet auch Match-Blöcke aus, wie für eine echte Verbindung von außen
  sshd_t=$(sshd -T -C user=ubuntu,host=pruefung,addr=203.0.113.1 2>/dev/null)
  for wert in "permitrootlogin no" "passwordauthentication no" "kbdinteractiveauthentication no" \
    "authenticationmethods publickey" "maxauthtries 3" "x11forwarding no" "allowagentforwarding no" \
    "allowtcpforwarding no"; do
    pruefe "sshd: $wert" grep -qx "$wert" <<<"$sshd_t"
  done
fi

# Nach außen lauscht per TCP höchstens SSH (Modus SSH_ERLAUBT=1), alles andere nur auf loopback. UDP bleibt außen
# vor: Dort binden auch Clients (DHCP), und eingehend ist ufw zu.
erlaubt='^$'
[ "$SSH_ERLAUBT" = 1 ] && erlaubt='^22$'
nach_aussen() { # lauschende TCP-Ports, die nicht nur an loopback gebunden sind
  ss -Htln | awk '{print $4}' | grep -vE '^(127\.|\[::1\]|\[::ffff:127\.)' | sed -E 's/.*:([0-9]+)$/\1/' | sort -u
}
offen=$(nach_aussen)
pruefe "TCP nach außen nur erlaubte Ports (gefunden: ${offen//$'\n'/ })" \
  bash -c '[ -z "$(grep -vE "$1" <<<"$2" | grep .)" ]' _ "$erlaubt" "$offen"
if [ "$SSH_ERLAUBT" = 1 ]; then
  pruefe "SSH lauscht auf Port 22" grep -qx 22 <<<"$offen"
else
  pruefe "ssh.socket und ssh.service maskiert" bash -c \
    '[ "$(systemctl is-enabled ssh.socket)" = masked ] && [ "$(systemctl is-enabled ssh.service)" = masked ]'
fi

# ── Firewall ─────────────────────────────────────────────────────────────────────────────────────
ufw_status=$(ufw status verbose)
pruefe "ufw aktiv" grep -q "^Status: active" <<<"$ufw_status"
pruefe "ufw: eingehend verweigert, ausgehend erlaubt" grep -q "Default: deny (incoming), allow (outgoing)" <<<"$ufw_status"
if [ "$SSH_ERLAUBT" = 1 ]; then
  pruefe "ufw: nur SSH, mit Rate-Limit" bash -c \
    '[ "$(grep -cE "(ALLOW|LIMIT) IN" <<<"$1")" = "$(grep -cE "^22/tcp( \(v6\))? +LIMIT IN" <<<"$1")" ]' _ "$ufw_status"
  pruefe "ufw: SSH-Regel vorhanden" grep -qE "^22/tcp +LIMIT IN" <<<"$ufw_status"
  # fail2ban braucht nach dem Start einige Sekunden, bis sein Socket antwortet
  timeout 30 bash -c 'until fail2ban-client ping >/dev/null 2>&1; do sleep 1; done'
  pruefe "fail2ban: sshd-Jail aktiv" fail2ban-client status sshd
else
  pruefe "ufw: keine erlaubten Ports" bash -c '! grep -qE "(ALLOW|LIMIT) IN" <<<"$1"' _ "$ufw_status"
fi

# ── Konten ───────────────────────────────────────────────────────────────────────────────────────
pruefe "root gesperrt" bash -c '[ "$(passwd -S root | cut -d" " -f2)" = L ]'
for u in ubuntu ssm-user; do
  id "$u" >/dev/null 2>&1 || continue
  pruefe "sudo: $u nichts ohne Passwort" bash -c '! sudo -l -U "$1" | grep -q "NOPASSWD"' _ "$u"
  pruefe "$u: Passwort gesperrt (sudo per Gruppe damit wirkungslos)" bash -c '[ "$(passwd -S "$1" | cut -d" " -f2)" = L ]' _ "$u"
  pruefe "$u in keiner Gruppe, die root gleichkommt (docker, lxd, disk)" bash -c \
    '! id -nG "$1" | grep -qwE "docker|lxd|disk"' _ "$u"
done
pruefe "sudo: Datei des SSM-Agents ohne Regel vorhanden (sonst legt er sie neu an)" bash -c   '[ -f /etc/sudoers.d/ssm-agent-users ] && ! grep -qv "^#" /etc/sudoers.d/ssm-agent-users'

# ── Kernel ───────────────────────────────────────────────────────────────────────────────────────
# Redirects je Interface: Der Kernel verknüpft „all“ und Interface per ODER, ein einzelner Wert wäre zu wenig
for k in accept_redirects send_redirects secure_redirects accept_source_route; do
  pruefe "sysctl: net.ipv4.conf.*.$k = 0" bash -c '! grep -qv "^0$" /proc/sys/net/ipv4/conf/*/"$1"' _ "$k"
done
for k in accept_redirects accept_source_route; do
  pruefe "sysctl: net.ipv6.conf.*.$k = 0" bash -c '! grep -qv "^0$" /proc/sys/net/ipv6/conf/*/"$1"' _ "$k"
done
for wert in "net.ipv4.tcp_syncookies = 1" "net.ipv4.icmp_echo_ignore_broadcasts = 1" "kernel.kptr_restrict = 2" \
  "kernel.dmesg_restrict = 1" "kernel.yama.ptrace_scope = 1" "kernel.unprivileged_bpf_disabled = 1" \
  "fs.protected_hardlinks = 1" "fs.protected_symlinks = 1" "fs.suid_dumpable = 0"; do
  pruefe "sysctl: $wert" bash -c '[ "$(sysctl -n "$1")" = "$2" ]' _ "${wert%% =*}" "${wert##*= }"
done

# ── Audit ────────────────────────────────────────────────────────────────────────────────────────
pruefe "auditd läuft" systemctl is-active auditd
audit_regeln=$(auditctl -l)
# Datei-Watches zeigt auditctl als „-k name“, Syscall- und Verzeichnisregeln als „key=name“
for k in identitaet rechte ssh zeit module; do
  pruefe "audit: Regeln $k geladen" grep -qE -- "(-k |key=)$k( |$)" <<<"$audit_regeln"
done
for k in zeit module; do # Syscall-Regeln für beide Architekturen, sonst umgingen 32-Bit-Aufrufe sie
  for a in b64 b32; do
    pruefe "audit: $k für $a" grep -qE -- "arch=$a .*key=$k( |$)" <<<"$audit_regeln"
  done
done

if [ -n "$(systemctl list-unit-files --no-legend apport.service)" ]; then
  pruefe "apport maskiert (setzte fs.suid_dumpable beim Start zurück)" bash -c '[ "$(systemctl is-enabled apport.service)" = masked ]'
fi

# ── Updates ──────────────────────────────────────────────────────────────────────────────────────
pruefe "unattended-upgrades konfiguriert" bash -c \
  "apt-config dump | grep -q 'APT::Periodic::Unattended-Upgrade \"1\"'"
for t in apt-daily.timer apt-daily-upgrade.timer; do
  pruefe "$t aktiv" bash -c '[ "$(systemctl is-enabled "$1")" = enabled ] && systemctl is-active -q "$1"' _ "$t"
done

if [ "$fehler" -gt 0 ]; then
  echo "FEHLER: $fehler Prüfung(en) nicht bestanden" >&2
  exit 1
fi
echo "ok – alle Prüfungen bestanden"
