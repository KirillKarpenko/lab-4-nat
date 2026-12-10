#!/usr/bin/env bash
set -u
EXEC1=${EXEC1:-"docker exec pc1"}
EXEC2=${EXEC2:-"docker exec pc2"}
EXEC3=${EXEC3:-"docker exec inet"}
CFG=${CFG:-/configs}; CAP=${CAP:-/captures}
OUT=${OUT:-results}; LOGS=${LOGS:-logs}; STEP=${STEP:-0}
WAN=eth0; LAN=eth1; INET=172.30.0.100

case "${1:-}" in
  nat) NAME=nat ;; ts) NAME=ts ;; 1|2|3|4|5) NAME=dr0$1 ;;
  *) echo "використання: $0 <nat|ts|1|2|3|4|5>"; exit 1 ;;
esac
mkdir -p "$OUT" "$LOGS" captures
exec > >(tee "$OUT/$NAME.txt") 2>&1

NOISE='^(Copyright|All rights|For info|Internet Systems|xid:|Listening on|Sending on|$)'
FIRST=1
h() {
  if [[ "$*" == Крок* ]]; then
    if [ "$STEP" = 1 ] && [ "$FIRST" = 0 ]; then
      sleep 0.5; printf '\n[Enter: наступний крок] ' >/dev/tty; read -r _ </dev/tty; clear >/dev/tty
    fi
    FIRST=0
  fi
  printf '\n=== %s ===\n' "$*"; }
p1() { printf 'pc1# %s\n' "$*"; $EXEC1 "$@"; }
p2() { printf 'pc2# %s\n' "$*"; $EXEC2 "$@"; }
p3() { printf 'inet# %s\n' "$*"; $EXEC3 "$@"; }
s1() { printf 'pc1# %s\n' "$*"; $EXEC1 sh -c "$*"; }
s2() { printf 'pc2# %s\n' "$*"; $EXEC2 sh -c "$*"; }
s3() { printf 'inet# %s\n' "$*"; $EXEC3 sh -c "$*"; }
note() { printf '[%s]\n' "$*"; }

dhcp_start() {
  $EXEC1 cp "$CFG/$1" /etc/dhcp/dhcpd.conf; $EXEC1 sh -c ': > /var/lib/dhcp/dhcpd.leases'
  $EXEC1 dhcpd -4 -d -cf /etc/dhcp/dhcpd.conf $LAN > "$LOGS/pc1-$NAME-dhcpd.log" 2>&1 &
  sleep 2; }
dhcp_stop() { $EXEC1 pkill -f "dhcpd -4" 2>/dev/null; }
cli_reset() { $EXEC2 sh -c "[ -s /run/dhclient.pid ] && kill \$(cat /run/dhclient.pid) 2>/dev/null; rm -f /run/dhclient.pid /var/lib/dhcp/dhclient.leases"
  $EXEC2 ip addr flush dev eth0; }
cli_get() {
  p2 dhclient -4 -v -1 -cf "$CFG/dhclient.conf" -pf /run/dhclient.pid eth0 2>&1 | grep -vE "$NOISE"; }
cli_quiet() { cli_reset; $EXEC2 dhclient -4 -1 -cf "$CFG/dhclient.conf" -pf /run/dhclient.pid eth0 >/dev/null 2>&1; }

nat_on() {
  p1 sysctl -w net.ipv4.ip_forward=1
  p1 iptables -t nat -A POSTROUTING -s 10.0.0.0/24 -o "${1:-$WAN}" -j MASQUERADE; }

cap_start() {
  note "tcpdump: pc1 $LAN -> captures/${NAME}_lan.pcap, pc1 $WAN -> captures/${NAME}_wan.pcap, inet eth0 -> captures/${NAME}_inet.pcap"
  $EXEC1 tcpdump -i $LAN -n -U -Z root -w "$CAP/${NAME}_lan.pcap" >/dev/null 2>&1 &
  $EXEC1 tcpdump -i $WAN -n -U -Z root -w "$CAP/${NAME}_wan.pcap" >/dev/null 2>&1 &
  $EXEC3 tcpdump -i eth0 -n -U -Z root -w "$CAP/${NAME}_inet.pcap" >/dev/null 2>&1 &
  sleep 1; }
cap_stop() { sleep 1
  $EXEC1 pkill -INT -f "tcpdump.*${NAME}_" 2>/dev/null; $EXEC3 pkill -INT -f "tcpdump.*${NAME}_" 2>/dev/null; sleep 1; }
cap_show() {
  local ex=$EXEC1 who=pc1; [ "$1" = inet ] && { ex=$EXEC3; who=inet; }
  printf '%s# tcpdump -n -r /captures/%s_%s.pcap %s\n' "$who" "$NAME" "$1" "$2"
  local out; out=$($ex tcpdump -n -r "$CAP/${NAME}_$1.pcap" $2 2>/dev/null | cut -c1-110)
  if [ -n "$out" ]; then echo "$out"; else echo "(жодного пакета)"; fi; }

prepare() {
  dhcp_start "$1"; cli_quiet
  [ "$2" = 1 ] && $EXEC1 sysctl -qw net.ipv4.ip_forward=1
  [ "$3" != none ] && $EXEC1 iptables -t nat -A POSTROUTING -s 10.0.0.0/24 -o "$3" -j MASQUERADE
  return 0; }

case "$1" in
nat)
  h "NAT: налаштування NAT на pc1 за допомогою iptables"
  h "Крок 1. Поточні правила iptables і стан маршрутизації на pc1"
  p1 iptables -L
  echo; p1 iptables -t nat -L
  echo; p1 sysctl net.ipv4.ip_forward
  h "Крок 2. Адреса pc2 від DHCP-сервера pc1, перевірка зв'язку до налаштування NAT"
  dhcp_start dhcpd.conf; cli_reset
  note "на pc1 запущено dhcpd -4 -cf /etc/dhcp/dhcpd.conf $LAN"
  cli_get
  p2 route -n
  p2 ping -c3 -W1 $INET
  h "Крок 3. Налаштування NAT на pc1"
  p1 iptables -t nat -F
  nat_on
  s1 "echo 'net.ipv4.ip_forward=1' >> /etc/sysctl.conf"
  s1 "tail -n 1 /etc/sysctl.conf"
  echo; p1 iptables -t nat -L
  h "Крок 4. Збереження правил і відновлення з файлу"
  s1 "iptables-save > /etc/iptables.rules"
  s1 "grep -A6 '^\*nat' /etc/iptables.rules"
  p1 iptables -t nat -F
  p1 iptables -t nat -L POSTROUTING
  s1 "iptables-restore < /etc/iptables.rules"
  p1 iptables -t nat -L POSTROUTING
  h "Крок 5. Перевірка NAT: ping з pc2 до вузла inet ($INET)"
  cap_start
  p2 ping -c4 $INET
  cap_stop
  cap_show lan icmp
  cap_show wan icmp
  cap_show inet icmp
  h "Крок 6. Таблиця трансляцій conntrack і лічильники правила MASQUERADE"
  p2 ping -c2 -q $INET >/dev/null
  p1 conntrack -L -p icmp
  echo; p1 iptables -t nat -L POSTROUTING -n -v
  h "Крок 7. Доступ pc2 до Інтернету через NAT"
  s2 "cat /etc/resolv.conf"
  p2 ping -c3 8.8.8.8
  p2 ping -c3 google.com
  dhcp_stop ;;
ts)
  h "TS: перевірки траблшутингу NAT з методичних вказівок"
  prepare dhcpd.conf 1 $WAN
  note "стенд налаштовано: dhcpd на pc1 ($LAN), pc2 отримав адресу, ip_forward=1, MASQUERADE -o $WAN"
  h "Крок 1. NAT-TC-01: локальний зв'язок pc1 і pc2, ARP-запит і відповідь"
  p1 ip neigh flush all; p2 ip neigh flush all
  cap_start
  p1 ping -c2 10.0.0.10
  p2 ping -c2 10.0.0.1
  cap_stop
  cap_show lan arp
  h "Крок 2. NAT-TC-02, NAT-TC-03: доступ pc1 до мережі wan, таблиці маршрутизації"
  p1 ping -c2 $INET
  p1 route -n
  p2 route -n
  h "Крок 3. NAT-TC-04..06: DHCP-сервер і правила NAT на pc1"
  s1 "grep -v '^$' /etc/dhcp/dhcpd.conf"
  note "у контейнері немає systemd, тому замість systemctl status isc-dhcp-server: pgrep"
  p1 pgrep -a dhcpd
  p2 ping -c2 -q $INET
  p1 iptables -t nat -L POSTROUTING -n -v
  h "Крок 4. NAT-TC-08: повторне отримання адреси клієнтом, DNS-сервери від DHCP"
  s2 "dhclient -r -pf /run/dhclient.pid eth0 2>/dev/null"; $EXEC2 rm -f /var/lib/dhcp/dhclient.leases
  cli_get
  s2 "cat /etc/resolv.conf"
  h "Крок 5. NAT-TC-07: зв'язок pc2 з DNS-сервером та Інтернетом"
  p2 ping -c3 8.8.8.8
  p2 ping -c3 google.com
  dhcp_stop ;;
1)
  h "DR-01: не ввімкнено маршрутизацію (net.ipv4.ip_forward = 0)"
  prepare dhcpd.conf 0 $WAN
  h "Крок 1. Налаштування з помилкою і симптом"
  note "правило MASQUERADE додано, але sysctl -w net.ipv4.ip_forward=1 не виконано"
  p1 iptables -t nat -L POSTROUTING -n
  cap_start
  p2 ping -c3 -W1 $INET
  cap_stop
  h "Крок 2. Діагностика"
  cap_show lan icmp
  cap_show wan icmp
  p1 sysctl net.ipv4.ip_forward
  p1 iptables -t nat -L POSTROUTING -n -v
  dhcp_stop ;;
2)
  h "DR-02: немає правила MASQUERADE"
  prepare dhcpd.conf 1 none
  h "Крок 1. Налаштування з помилкою і симптом"
  note "маршрутизацію ввімкнено, правило NAT не додано"
  p1 sysctl net.ipv4.ip_forward
  p1 iptables -t nat -L POSTROUTING -n
  cap_start
  p2 ping -c3 -W1 $INET
  cap_stop
  h "Крок 2. Діагностика"
  cap_show wan icmp
  cap_show inet icmp
  p3 ip route get 10.0.0.10
  dhcp_stop ;;
3)
  h "DR-03: правило MASQUERADE на неправильному інтерфейсі"
  prepare dhcpd.conf 1 $LAN
  h "Крок 1. Налаштування з помилкою і симптом"
  note "правило додано командою iptables -t nat -A POSTROUTING -s 10.0.0.0/24 -o $LAN -j MASQUERADE"
  p1 iptables -t nat -L POSTROUTING -n
  cap_start
  p2 ping -c3 -W1 $INET
  cap_stop
  h "Крок 2. Діагностика"
  p1 iptables -t nat -L POSTROUTING -n -v
  p1 ip route get $INET
  cap_show wan icmp
  dhcp_stop ;;
4)
  h "DR-04: DHCP не передає клієнту шлюз (немає option routers)"
  prepare dr04_norouter.conf 1 $WAN
  h "Крок 1. Налаштування з помилкою і симптом"
  printf 'pc1# diff -u configs/dhcpd.conf /etc/dhcp/dhcpd.conf   (внесена помилка)\n'
  $EXEC1 diff -u "$CFG/dhcpd.conf" /etc/dhcp/dhcpd.conf | tail -n +3
  p2 ping -c3 -W1 $INET
  p2 ping -c2 -W1 10.0.0.1
  h "Крок 2. Діагностика"
  p2 route -n
  s2 "grep -E 'fixed-address|routers|domain-name-servers' /var/lib/dhcp/dhclient.leases"
  p1 iptables -t nat -L POSTROUTING -n -v
  dhcp_stop ;;
5)
  h "DR-05: DHCP передає клієнту неіснуючий DNS-сервер"
  prepare dr05_dns.conf 1 $WAN
  h "Крок 1. Налаштування з помилкою і симптом"
  printf 'pc1# diff -u configs/dhcpd.conf /etc/dhcp/dhcpd.conf   (внесена помилка)\n'
  $EXEC1 diff -u "$CFG/dhcpd.conf" /etc/dhcp/dhcpd.conf | tail -n +3
  p2 ping -c2 $INET
  p2 ping -c2 google.com
  p2 nslookup google.com
  h "Крок 2. Діагностика"
  s2 "cat /etc/resolv.conf"
  p2 ping -c2 -W1 10.0.0.53
  p2 ip neigh show 10.0.0.53
  dhcp_stop ;;
esac
cli_reset
