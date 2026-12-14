#!/bin/bash

CONF=/etc/dhcp/dhcpd.conf
LEASES=${LEASES:-/var/lib/dhcp/dhcpd.leases}
CLIENT_USER=${CLIENT_USER:-student}
PRINTER=192.168.10.50
FILESRV=192.168.10.51
DIR=$(cd "$(dirname "$0")" && pwd)

[ "$EUID" -eq 0 ] || { echo "Run with sudo: sudo $0" >&2; exit 1; }

if [ ! -x "$DIR/leasetable" ] || [ "$DIR/leasetable.c" -nt "$DIR/leasetable" ]; then
    gcc -Wall -o "$DIR/leasetable" "$DIR/leasetable.c" || { echo "Install gcc: sudo apt install gcc" >&2; exit 2; }
fi

read -rsp "Samba password for staffuser (Enter to skip file test): " SMB_PASS; echo

REPORT="$DIR/report-$(date +%Y%m%d-%H%M%S).txt"
exec > >(tee >(sed -u 's/\x1b\[[0-9;]*m//g' > "$REPORT")) 2>&1

G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'
pass=0; fail=0; skip=0

title() { printf '\n%s== %s ==%s\n' "$B" "$1" "$N"; }
result() {  
    case $1 in
        PASS) ((pass++)); c=$G ;;
        FAIL) ((fail++)); c=$R ;;
        *)    ((skip++)); c=$Y ;;
    esac
    printf '  [%s%s%s] %s\n' "$c" "$1" "$N" "$2"
}
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then result PASS "$d"; else result FAIL "$d"; fi; }
port_open() { timeout 3 bash -c "</dev/tcp/$1/$2" 2>/dev/null; }
on() {  
    local ip=$1; shift
    sudo -u "${SUDO_USER:-root}" ssh -o BatchMode=yes -o ConnectTimeout=5 \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
        "$CLIENT_USER@$ip" "$@"
}

printf '%sOFFICE NETWORK DHCP REPORT%s   %s\n' "$B" "$N" "$(date '+%d %b %Y %H:%M:%S')"

title "1. DHCP server, router and firewall"
check "DHCP service is running"            systemctl is-active --quiet isc-dhcp-server
check "DHCP service starts on boot"        systemctl is-enabled --quiet isc-dhcp-server
check "dhcpd.conf has no syntax error"     dhcpd -t -cf "$CONF"
check "StaffNet gateway 192.168.10.1 up"   bash -c "ip -4 addr | grep -q 'inet 192.168.10.1/24'"
check "GuestNet gateway 192.168.20.1 up"   bash -c "ip -4 addr | grep -q 'inet 192.168.20.1/24'"
check "IP forwarding is on"                grep -qx 1 /proc/sys/net/ipv4/ip_forward
check "NAT (MASQUERADE) rule present"      bash -c "iptables -t nat -S | grep -q MASQUERADE"
check "Firewall default FORWARD is DROP"   bash -c "iptables -S FORWARD | grep -qx -- '-P FORWARD DROP'"
check "Guest to Staff DROP rule present"   bash -c "iptables -S FORWARD | grep -Eq -- '-i [^ ]+ -o [^ ]+ -j DROP'"

title "2. Printer and file server (fixed IP)"
declare -A UP
for item in "Printer $PRINTER 08:00:27:aa:00:50 631" "File_server $FILESRV 08:00:27:aa:00:51 445"; do
    read -r name ip mac port <<< "$item"; name=${name/_/ }
    ping -c 1 -W 2 "$ip" >/dev/null 2>&1
    check "$name $ip has the reserved MAC $mac" bash -c "ip neigh show $ip | grep -qi $mac"
    if port_open "$ip" "$port"; then UP[$port]=1; result PASS "$name service answers on port $port"
    else UP[$port]=0; result FAIL "$name service answers on port $port"; fi
done

test_client() {  # test_client staff|guest
    local role=$1 net lo=100 hi ip addr last
    if [ "$role" = staff ]; then net=192.168.10.; hi=200; ip=$STAFF_IP
    else net=192.168.20.; hi=150; ip=$GUEST_IP; fi
    [ -n "$ip" ] || ip=$("$DIR/leasetable" "$LEASES" --find "$role-client" "$net")

    if [ -z "$ip" ]; then result FAIL "$role-client has no active lease (is the VM on?)"; return; fi
    if ! on "$ip" true </dev/null; then
        result SKIP "Cannot SSH to $role-client ($ip), its tests did not run"; return
    fi

    addr=$(on "$ip" "ip -4 -o addr show scope global" </dev/null | grep -F " $net" | head -1)
    last=$(echo "$addr" | awk '{print $4}' | cut -d/ -f1); last=${last##*.}
    if [[ $addr == *dynamic* ]] && ((last >= lo && last <= hi)); then
        result PASS "Got a dynamic IP from the pool: $net$last"
    else result FAIL "Dynamic IP from pool $net$lo-$hi"; fi

    check "Can reach the internet (ping 8.8.8.8)" on "$ip" "ping -c 2 -W 3 8.8.8.8"
    check "Can resolve names (DNS)"               on "$ip" "getent hosts google.com"

    local label target port state
    for item in "printer $PRINTER 631" "file_server $FILESRV 445" "server_gateway 192.168.10.1 22"; do
        read -r label target port <<< "$item"; label=${label/_/ }
        [ "$label" = "server gateway" ] && [ "$role" = staff ] && continue
        state=$(on "$ip" "timeout 3 bash -c '</dev/tcp/$target/$port' 2>/dev/null && echo OPEN || echo CLOSED" </dev/null)
        if [ "$role" = staff ]; then
            [ "$state" = OPEN ] && result PASS "Staff CAN access the $label" || result FAIL "Staff CAN access the $label"
        elif [ "${UP[$port]:-1}" = 0 ]; then
            result SKIP "Guest block on $label cannot be proven while the service is down"
        else
            [ "$state" = CLOSED ] && result PASS "Guest CANNOT access the $label (blocked)" \
                                  || result FAIL "Guest CANNOT access the $label"
        fi
    done

    if [ "$role" = staff ]; then
        check "Staff can send a print job" on "$ip" "echo 'report test page' | lp -h $PRINTER -d OfficePrinter"
        if [ -n "$SMB_PASS" ]; then
            if printf 'username=staffuser\npassword=%s\n' "$SMB_PASS" | on "$ip" \
                'f=$(mktemp); cat >"$f"; smbclient //192.168.10.51/OfficeShare -A "$f" -c "put /etc/hostname report-test.txt; del report-test.txt"; s=$?; rm -f "$f"; exit $s' >/dev/null 2>&1
            then result PASS "Staff can upload a file to OfficeShare"
            else result FAIL "Staff can upload a file to OfficeShare"; fi
        else result SKIP "File upload test (no password given)"; fi
    else
        check "Guest ping to printer is lost" on "$ip" "! ping -c 2 -W 2 $PRINTER"
        check "Guest ping to file server is lost" on "$ip" "! ping -c 2 -W 2 $FILESRV"
    fi
}

title "3. Staff client";  test_client staff
title "4. Guest client";  test_client guest

title "5. Scripts, scheduling and logging"
check "safe-update.sh installed"          test -x /usr/local/sbin/safe-update.sh
check "monitor.sh installed"              test -x /usr/local/sbin/monitor.sh
check "monitor.sh is scheduled in cron"   bash -c "crontab -l | grep -v '^#' | grep -q monitor.sh"
check "Leases are being logged"           bash -c "grep -q DHCPACK /var/log/dhcpd.log || journalctl -u isc-dhcp-server | grep -q DHCPACK"

title "6. Dynamic IP leases and time left"
"$DIR/leasetable" "$LEASES"

title "SUMMARY"
printf '  %sPassed: %d%s   %sFailed: %d%s   %sSkipped: %d%s\n' "$G" $pass "$N" "$R" $fail "$N" "$Y" $skip "$N"
if ((fail == 0 && skip == 0)); then printf '  %sALL REQUIREMENTS ARE WORKING%s\n' "$G$B" "$N"
else printf '  %sCheck the FAIL and SKIP lines above%s\n' "$R$B" "$N"; fi
printf '  Report saved to %s\n' "$REPORT"
((fail == 0))
