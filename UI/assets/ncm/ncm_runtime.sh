#!/system/bin/sh

set -u

RUNTIME_DIR=/data/adb/usb_sub/ncm
STATE_PATH=$RUNTIME_DIR/state
PID_PATH=$RUNTIME_DIR/dnsmasq.pid
LEASE_PATH=$RUNTIME_DIR/dnsmasq.leases
LOG_PATH=$RUNTIME_DIR/runtime.log
FORWARD_CHAIN=HYPERUSB_NCM_FORWARD
NAT_CHAIN=HYPERUSB_NCM_POSTROUTING
ROUTE_TABLE=200
RULE_PRIORITY=10000
RETURN_RULE_PRIORITY=10001

mkdir -p "$RUNTIME_DIR"
chmod 700 "$RUNTIME_DIR"

log_stage() {
  printf '%s stage=%s %s\n' "$(date '+%F %T')" "$1" "$2" >> "$LOG_PATH"
}

cleanup_firewall() {
  iptables -D FORWARD -j "$FORWARD_CHAIN" 2>/dev/null || true
  iptables -F "$FORWARD_CHAIN" 2>/dev/null || true
  iptables -X "$FORWARD_CHAIN" 2>/dev/null || true
  iptables -t nat -D POSTROUTING -j "$NAT_CHAIN" 2>/dev/null || true
  iptables -t nat -F "$NAT_CHAIN" 2>/dev/null || true
  iptables -t nat -X "$NAT_CHAIN" 2>/dev/null || true
}

stop_runtime() {
  if [ -r "$PID_PATH" ]; then
    cleanup_pid=$(cat "$PID_PATH" 2>/dev/null || true)
    case "$cleanup_pid" in *[!0-9]*|'') ;; *) kill "$cleanup_pid" 2>/dev/null || true ;; esac
  fi
  cleanup_firewall
  cleanup_subnet=''
  cleanup_old_forward=''
  if [ -r "$STATE_PATH" ]; then
    cleanup_subnet=$(sed -n 's/^subnet=//p' "$STATE_PATH" | head -1)
    cleanup_old_forward=$(sed -n 's/^old_forward=//p' "$STATE_PATH" | head -1)
  fi
  case "$cleanup_subnet" in
    [0-9]*.[0-9]*.[0-9]*.0)
      ip rule del pref "$RULE_PRIORITY" from "${cleanup_subnet}/24" lookup "$ROUTE_TABLE" 2>/dev/null || true
      ip rule del pref "$RETURN_RULE_PRIORITY" to "${cleanup_subnet}/24" lookup "$ROUTE_TABLE" 2>/dev/null || true
      ip route flush table "$ROUTE_TABLE" 2>/dev/null || true
      ;;
  esac
  case "$cleanup_old_forward" in
    0|1) sysctl -w net.ipv4.ip_forward="$cleanup_old_forward" >/dev/null 2>&1 || true ;;
  esac
  rm -f "$PID_PATH" "$LEASE_PATH" "$STATE_PATH"
  log_stage cleanup ok
}

fail_start() {
  stage=$1
  message=$2
  log_stage "$stage" "failed=$message"
  stop_runtime
  printf 'ncm_runtime_failed stage=%s error=%s\n' "$stage" "$message" >&2
  exit 1
}

configure_firewall() {
  cleanup_firewall
  mode=$1
  ifname=$2
  egress=$3
  subnet=$4
  iptables -N "$FORWARD_CHAIN" >> "$LOG_PATH" 2>&1 || { log_stage firewall filter_create; return 1; }
  iptables -I FORWARD 1 -j "$FORWARD_CHAIN" >> "$LOG_PATH" 2>&1 || { log_stage firewall filter_attach; return 1; }
  iptables -A "$FORWARD_CHAIN" -i "$ifname" -o "$egress" -j ACCEPT >> "$LOG_PATH" 2>&1 || { log_stage firewall filter_forward; return 1; }
  iptables -A "$FORWARD_CHAIN" -i "$egress" -o "$ifname" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT >> "$LOG_PATH" 2>&1 || { log_stage firewall filter_return; return 1; }
  if [ "$mode" = direct ]; then
    iptables -t nat -N "$NAT_CHAIN" >> "$LOG_PATH" 2>&1 || { log_stage firewall nat_create; return 1; }
    iptables -t nat -I POSTROUTING 1 -j "$NAT_CHAIN" >> "$LOG_PATH" 2>&1 || { log_stage firewall nat_attach; return 1; }
    log_stage firewall "nat_source=${subnet}/24"
    iptables -t nat -A "$NAT_CHAIN" -s "${subnet}/24" -o "$egress" -j MASQUERADE >> "$LOG_PATH" 2>&1 || { log_stage firewall nat_masquerade; return 1; }
  fi
}

start_runtime() {
  ifname=''
  phone_ip=''
  computer_ip=''
  host_mac=''
  dhcp=false
  mode=direct
  tunnel=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --ifname) ifname=${2-}; shift 2 ;;
      --phone-ip) phone_ip=${2-}; shift 2 ;;
      --computer-ip) computer_ip=${2-}; shift 2 ;;
      --host-mac) host_mac=${2-}; shift 2 ;;
      --dhcp) dhcp=${2-}; shift 2 ;;
      --mode) mode=${2-}; shift 2 ;;
      --tunnel) tunnel=${2-}; shift 2 ;;
      *) fail_start arguments "unknown_option_$1" ;;
    esac
  done
  [ -n "$ifname" ] || fail_start arguments missing_ifname
  [ -n "$phone_ip" ] || fail_start arguments missing_phone_ip
  [ -n "$computer_ip" ] || fail_start arguments missing_computer_ip
  [ -n "$host_mac" ] || fail_start arguments missing_host_mac
  case "$dhcp" in true|false) ;; *) fail_start arguments invalid_dhcp ;; esac
  case "$mode" in direct|clash) ;; *) fail_start arguments invalid_mode ;; esac
  subnet=$(printf '%s\n' "$phone_ip" | awk -F. 'NF == 4 {print $1 "." $2 "." $3 ".0"}')
  [ -n "$subnet" ] || fail_start arguments invalid_phone_ip
  log_stage arguments "ifname=$ifname phone_ip=$phone_ip subnet=$subnet mode=$mode"

  stop_runtime
  old_forward=$(sysctl -n net.ipv4.ip_forward 2>/dev/null) || fail_start forwarding read_ip_forward
  printf 'ifname=%s\nsubnet=%s\nphone_ip=%s\ncomputer_ip=%s\ndhcp=%s\nmode=%s\negress=%s\nold_forward=%s\n' \
    "$ifname" "$subnet" "$phone_ip" "$computer_ip" "$dhcp" "$mode" '' "$old_forward" > "$STATE_PATH"

  ip rule del pref "$RULE_PRIORITY" from "${subnet}/24" lookup "$ROUTE_TABLE" 2>/dev/null || true
  ip rule del pref "$RETURN_RULE_PRIORITY" to "${subnet}/24" lookup "$ROUTE_TABLE" 2>/dev/null || true
  ip route flush table "$ROUTE_TABLE" 2>/dev/null || true
  ip link set dev "$ifname" up >> "$LOG_PATH" 2>&1 || fail_start interface link_up
  ip addr flush dev "$ifname" scope global >> "$LOG_PATH" 2>&1 || fail_start interface address_flush
  ip addr replace "$phone_ip/24" dev "$ifname" >> "$LOG_PATH" 2>&1 || fail_start interface address_replace
  log_stage interface ok

  if [ "$mode" = clash ]; then
    [ -n "$tunnel" ] || fail_start routing clash_tunnel_missing
    ip link show "$tunnel" 2>/dev/null | grep -q UP || fail_start routing clash_tunnel_down
    ip route replace table "$ROUTE_TABLE" "${subnet}/24" dev "$ifname" scope link >> "$LOG_PATH" 2>&1 || fail_start routing subnet_route
    ip route replace table "$ROUTE_TABLE" default dev "$tunnel" >> "$LOG_PATH" 2>&1 || fail_start routing default_route
    ip rule add pref "$RULE_PRIORITY" from "${subnet}/24" lookup "$ROUTE_TABLE" >> "$LOG_PATH" 2>&1 || fail_start routing policy_rule
    egress=$tunnel
    dns_a=1.1.1.1
    dns_b=8.8.8.8
  else
    direct_route=$(ip -4 route get 1.1.1.1 2>/dev/null)
    egress=$(printf '%s\n' "$direct_route" | awk '{for (i=1; i<=NF; i++) if ($i == "dev") {print $(i+1); exit}}')
    direct_gateway=$(printf '%s\n' "$direct_route" | awk '{for (i=1; i<=NF; i++) if ($i == "via") {print $(i+1); exit}}')
    [ -n "$egress" ] || fail_start routing direct_egress_missing
    ip route replace table "$ROUTE_TABLE" "${subnet}/24" dev "$ifname" scope link >> "$LOG_PATH" 2>&1 || fail_start routing subnet_route
    if [ -n "$direct_gateway" ]; then
      ip route replace table "$ROUTE_TABLE" default via "$direct_gateway" dev "$egress" >> "$LOG_PATH" 2>&1 || fail_start routing default_route
    else
      ip route replace table "$ROUTE_TABLE" default dev "$egress" >> "$LOG_PATH" 2>&1 || fail_start routing default_route
    fi
    ip rule add pref "$RULE_PRIORITY" from "${subnet}/24" lookup "$ROUTE_TABLE" >> "$LOG_PATH" 2>&1 || fail_start routing policy_rule
    dns_a=$(getprop net.dns1)
    dns_b=$(getprop net.dns2)
    case "$dns_a" in ''|127.*) dns_a=1.1.1.1 ;; esac
    case "$dns_b" in ''|127.*) dns_b=8.8.8.8 ;; esac
  fi
  ip rule add pref "$RETURN_RULE_PRIORITY" to "${subnet}/24" lookup "$ROUTE_TABLE" >> "$LOG_PATH" 2>&1 || fail_start routing return_policy_rule
  log_stage routing "ok egress=$egress"

  firewall_ok=false
  attempt=1
  while [ "$attempt" -le 3 ]; do
    if configure_firewall "$mode" "$ifname" "$egress" "$subnet"; then
      firewall_ok=true
      break
    fi
    log_stage firewall "retry=$attempt"
    sleep 1
    attempt=$((attempt + 1))
  done
  [ "$firewall_ok" = true ] || fail_start firewall iptables_reconcile
  log_stage firewall ok

  sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || fail_start forwarding enable
  if [ "$dhcp" = true ]; then
    setsid /system/bin/dnsmasq --keep-in-foreground --port=0 --interface="$ifname" --bind-interfaces \
      --dhcp-range="$computer_ip,$computer_ip,255.255.255.0,12h" \
      --dhcp-host="$host_mac,$computer_ip,12h" --dhcp-option="3,$phone_ip" \
      --dhcp-option="6,$dns_a,$dns_b" --dhcp-leasefile="$LEASE_PATH" \
      --pid-file="$PID_PATH" >> "$LOG_PATH" 2>&1 &
    echo $! > "$PID_PATH"
    sleep 1
    kill -0 "$(cat "$PID_PATH")" 2>/dev/null || fail_start dhcp dnsmasq_exited
  fi
  log_stage dhcp "ok enabled=$dhcp"

  printf 'ifname=%s\nsubnet=%s\nphone_ip=%s\ncomputer_ip=%s\ndhcp=%s\nmode=%s\negress=%s\nold_forward=%s\n' \
    "$ifname" "$subnet" "$phone_ip" "$computer_ip" "$dhcp" "$mode" "$egress" "$old_forward" > "$STATE_PATH"
  log_stage verify ok
}

case "${1-}" in
  start) shift; start_runtime "$@" ;;
  stop) stop_runtime ;;
  status) [ -r "$STATE_PATH" ] && cat "$STATE_PATH" ;;
  *) printf 'usage: %s start|stop|status\n' "$0" >&2; exit 2 ;;
esac
