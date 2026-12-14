#!/bin/bash
CONF=/etc/dhcp/dhcpd.conf
LEASES=/var/lib/dhcp/dhcpd.leases
LOG=/var/log/dhcp-monitor.log
THRESHOLD=${THRESHOLD:-80}

[ "$EUID" -eq 0 ] || { echo "Run as root" >&2; exit 1; }
[ -r "$LEASES" ] && [ -r "$CONF" ] || { echo "Config or lease file missing" >&2; exit 2; }

active=$(awk '/^lease /{ip=$2} $1=="binding" && $2=="state"{s=$3; sub(/;/,"",s); st[ip]=s} END{for(i in st) if(st[i]=="active") print i}' "$LEASES")

alert=0
while read -r lo hi; do
  prefix=${lo%.*}; first=${lo##*.}; last=${hi##*.}
  size=$((last - first + 1))
  used=$(echo "$active" | awk -F. -v p="$prefix" -v s="$first" -v e="$last" 'NF==4 && ($1"."$2"."$3)==p && $4>=s && $4<=e {c++} END{print c+0}')
  pct=$((used * 100 / size))
  case "$prefix" in
    192.168.10) name=StaffNet ;;
    192.168.20) name=GuestNet ;;
    *) name=$prefix ;;
  esac
  msg="$name pool $lo-$hi: $used/$size leases ($pct%)"
  echo "$(date '+%F %T') $msg" >> "$LOG"
  if [ "$pct" -ge "$THRESHOLD" ]; then
    echo "ALERT: $msg"
    logger -p local7.warning -t dhcp-monitor "ALERT: $msg"
    alert=1
  else
    echo "OK: $msg"
  fi
done < <(awk '$1=="range"{gsub(";",""); print $2, $3}' "$CONF")

exit $alert
