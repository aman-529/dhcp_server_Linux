#!/bin/bash
# safe-update.sh - apply a new dhcpd.conf safely, roll back on failure
CONF=/etc/dhcp/dhcpd.conf
BACKUP_DIR=/var/backups/dhcp
LOG=/var/log/safe-update.log
NEW="$1"

log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

[ "$EUID" -eq 0 ] || { echo "Run as root" >&2; exit 1; }
[ -f "$NEW" ] || { echo "Usage: $0 <new-dhcpd.conf>" >&2; exit 2; }

mkdir -p "$BACKUP_DIR" && chmod 700 "$BACKUP_DIR"
BK="$BACKUP_DIR/dhcpd.conf.$(date +%Y%m%d-%H%M%S)"
cp -p "$CONF" "$BK" || { log "ERROR backup failed"; exit 3; }
log "Backup saved: $BK"

rollback() {
  cp -p "$BK" "$CONF"
  systemctl restart isc-dhcp-server
  log "ROLLED BACK to $BK"
}

cp "$NEW" "$CONF"
if ! dhcpd -t -cf "$CONF" 2>>"$LOG"; then
  log "ERROR syntax check failed"
  rollback
  exit 4
fi

systemctl restart isc-dhcp-server
sleep 2
if ! systemctl is-active --quiet isc-dhcp-server; then
  log "ERROR service did not start"
  rollback
  exit 5
fi

log "SUCCESS new config is live"
exit 0
