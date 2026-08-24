#!/system/bin/sh

set -u

RUNTIME_DIR=/data/adb/usb_sub/ncm
STATE_PATH=$RUNTIME_DIR/state
PID_PATH=$RUNTIME_DIR/dnsmasq.pid
LEASE_PATH=$RUNTIME_DIR/dnsmasq.leases
LOG_PATH=$RUNTIME_DIR/runtime.log
FORWARD_CHAIN=HYPERUSB_NCM_FORWARD
NAT_CHAIN=HYPERUSB_NCM_POSTROUTING
OWNER=hyperusb-ncm-v1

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

choose_route_table() {
  candidate=200
  while [ "$candidate" -le 249 ]; do
    if ! ip route show table "$candidate" 2>/dev/null | grep -q .; then
      printf '%s\n' "$candidate"
      return 0
    fi
    candidate=$((candidate + 1))
  done
  return 1
}

choose_rule_priority() {
  candidate=$1
  while [ "$candidate" -le 10199 ]; do
    if ! ip rule show 2>/dev/null | grep -q "^$candidate:"; then
      printf '%s\n' "$candidate"
      return 0
    fi
    candidate=$((candidate + 1))
  done
  return 1
}

stop_runtime() {
  if [ ! -r "$STATE_PATH" ]; then
    log_stage cleanup no_owned_state
    return 0
  fi
  cleanup_owner=$(sed -n 's/^runtime_owner=//p' "$STATE_PATH" | head -1)
  if [ "$cleanup_owner" != "$OWNER" ]; then
    log_stage cleanup skipped_unowned
    return 0
  fi
  cleanup_subnet=$(sed -n 's/^subnet=//p' "$STATE_PATH" | head -1)
  cleanup_old_forward=$(sed -n 's/^old_forward=//p' "$STATE_PATH" | head -1)
  cleanup_ifname=$(sed -n 's/^ifname=//p' "$STATE_PATH" | head -1)
  cleanup_egress=$(sed -n 's/^egress=//p' "$STATE_PATH" | head -1)
  cleanup_route_table=$(sed -n 's/^route_table=//p' "$STATE_PATH" | head -1)
  cleanup_rule_priority=$(sed -n 's/^rule_priority=//p' "$STATE_PATH" | head -1)
  cleanup_return_rule_priority=$(sed -n 's/^return_rule_priority=//p' "$STATE_PATH" | head -1)
  cleanup_default_gateway=$(sed -n 's/^default_gateway=//p' "$STATE_PATH" | head -1)
  if [ -r "$PID_PATH" ]; then
    cleanup_pid=$(cat "$PID_PATH" 2>/dev/null || true)
    case "$cleanup_pid" in
      *[!0-9]*|'') ;;
      *)
        cleanup_cmdline=$(tr '\000' ' ' < "/proc/$cleanup_pid/cmdline" 2>/dev/null || true)
        case "$cleanup_cmdline" in
          *dnsmasq*"--interface=$cleanup_ifname"*)
            kill "$cleanup_pid" 2>/dev/null || true
            cleanup_wait=0
            while kill -0 "$cleanup_pid" 2>/dev/null && [ "$cleanup_wait" -lt 20 ]; do
              sleep 0.1
              cleanup_wait=$((cleanup_wait + 1))
            done
            if kill -0 "$cleanup_pid" 2>/dev/null; then
              log_stage cleanup dnsmasq_exit_timeout
            fi
            ;;
          *) log_stage cleanup dnsmasq_pid_unverified ;;
        esac
        ;;
    esac
  fi
  cleanup_firewall
  case "$cleanup_subnet:$cleanup_route_table:$cleanup_rule_priority:$cleanup_return_rule_priority" in
    [0-9]*.[0-9]*.[0-9]*.0:[0-9]*:[0-9]*:[0-9]*)
      ip rule del pref "$cleanup_rule_priority" from "${cleanup_subnet}/24" lookup "$cleanup_route_table" 2>/dev/null || true
      ip rule del pref "$cleanup_return_rule_priority" to "${cleanup_subnet}/24" lookup "$cleanup_route_table" 2>/dev/null || true
      ip route del table "$cleanup_route_table" "${cleanup_subnet}/24" dev "$cleanup_ifname" scope link 2>/dev/null || true
      if [ -n "$cleanup_default_gateway" ]; then
        ip route del table "$cleanup_route_table" default via "$cleanup_default_gateway" dev "$cleanup_egress" 2>/dev/null || true
      else
        ip route del table "$cleanup_route_table" default dev "$cleanup_egress" 2>/dev/null || true
      fi
      ;;
  esac
  case "$cleanup_old_forward" in
    0|1)
      cleanup_current_forward=$(sysctl -n net.ipv4.ip_forward 2>/dev/null || true)
      [ "$cleanup_current_forward" = 1 ] && sysctl -w net.ipv4.ip_forward="$cleanup_old_forward" >/dev/null 2>&1 || true
      ;;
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
  owner=''
  session_token=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --ifname) ifname=${2-}; shift 2 ;;
      --phone-ip) phone_ip=${2-}; shift 2 ;;
      --computer-ip) computer_ip=${2-}; shift 2 ;;
      --host-mac) host_mac=${2-}; shift 2 ;;
      --dhcp) dhcp=${2-}; shift 2 ;;
      --mode) mode=${2-}; shift 2 ;;
      --tunnel) tunnel=${2-}; shift 2 ;;
      --owner) owner=${2-}; shift 2 ;;
      --session-token) session_token=${2-}; shift 2 ;;
      *) fail_start arguments "unknown_option_$1" ;;
    esac
  done
  [ -n "$ifname" ] || fail_start arguments missing_ifname
  [ -n "$phone_ip" ] || fail_start arguments missing_phone_ip
  [ -n "$computer_ip" ] || fail_start arguments missing_computer_ip
  [ -n "$host_mac" ] || fail_start arguments missing_host_mac
  [ -n "$owner" ] || fail_start arguments missing_owner
  [ -n "$session_token" ] || fail_start arguments missing_session_token
  case "$dhcp" in true|false) ;; *) fail_start arguments invalid_dhcp ;; esac
  case "$mode" in direct|clash) ;; *) fail_start arguments invalid_mode ;; esac
  subnet=$(printf '%s\n' "$phone_ip" | awk -F. 'NF == 4 {print $1 "." $2 "." $3 ".0"}')
  [ -n "$subnet" ] || fail_start arguments invalid_phone_ip
  log_stage arguments "ifname=$ifname phone_ip=$phone_ip subnet=$subnet mode=$mode"

  stop_runtime
  route_table=$(choose_route_table) || fail_start routing route_table_unavailable
  rule_priority=$(choose_rule_priority 10000) || fail_start routing rule_priority_unavailable
  return_rule_priority=$(choose_rule_priority $((rule_priority + 1))) || fail_start routing return_rule_priority_unavailable
  old_forward=$(sysctl -n net.ipv4.ip_forward 2>/dev/null) || fail_start forwarding read_ip_forward
  printf 'runtime_owner=%s\nowner=%s\nsession_token=%s\nifname=%s\nsubnet=%s\nphone_ip=%s\ncomputer_ip=%s\ndhcp=%s\nmode=%s\negress=%s\nroute_table=%s\nrule_priority=%s\nreturn_rule_priority=%s\ndefault_gateway=%s\nold_forward=%s\n' \
    "$OWNER" "$owner" "$session_token" "$ifname" "$subnet" "$phone_ip" "$computer_ip" "$dhcp" "$mode" '' "$route_table" "$rule_priority" "$return_rule_priority" '' "$old_forward" > "$STATE_PATH"

  ip link set dev "$ifname" up >> "$LOG_PATH" 2>&1 || fail_start interface link_up
  ip addr flush dev "$ifname" scope global >> "$LOG_PATH" 2>&1 || fail_start interface address_flush
  ip addr replace "$phone_ip/24" dev "$ifname" >> "$LOG_PATH" 2>&1 || fail_start interface address_replace
  log_stage interface ok

  if [ "$mode" = clash ]; then
    [ -n "$tunnel" ] || fail_start routing clash_tunnel_missing
    ip link show "$tunnel" 2>/dev/null | grep -q UP || fail_start routing clash_tunnel_down
    ip route replace table "$route_table" "${subnet}/24" dev "$ifname" scope link >> "$LOG_PATH" 2>&1 || fail_start routing subnet_route
    ip route replace table "$route_table" default dev "$tunnel" >> "$LOG_PATH" 2>&1 || fail_start routing default_route
    ip rule add pref "$rule_priority" from "${subnet}/24" lookup "$route_table" >> "$LOG_PATH" 2>&1 || fail_start routing policy_rule
    egress=$tunnel
    default_gateway=''
    dns_a=1.1.1.1
    dns_b=8.8.8.8
  else
    direct_route=$(ip -4 route get 1.1.1.1 2>/dev/null)
    egress=$(printf '%s\n' "$direct_route" | awk '{for (i=1; i<=NF; i++) if ($i == "dev") {print $(i+1); exit}}')
    direct_gateway=$(printf '%s\n' "$direct_route" | awk '{for (i=1; i<=NF; i++) if ($i == "via") {print $(i+1); exit}}')
    [ -n "$egress" ] || fail_start routing direct_egress_missing
    ip route replace table "$route_table" "${subnet}/24" dev "$ifname" scope link >> "$LOG_PATH" 2>&1 || fail_start routing subnet_route
    if [ -n "$direct_gateway" ]; then
      ip route replace table "$route_table" default via "$direct_gateway" dev "$egress" >> "$LOG_PATH" 2>&1 || fail_start routing default_route
    else
      ip route replace table "$route_table" default dev "$egress" >> "$LOG_PATH" 2>&1 || fail_start routing default_route
    fi
    ip rule add pref "$rule_priority" from "${subnet}/24" lookup "$route_table" >> "$LOG_PATH" 2>&1 || fail_start routing policy_rule
    default_gateway=$direct_gateway
    dns_a=$(getprop net.dns1)
    dns_b=$(getprop net.dns2)
    case "$dns_a" in ''|127.*) dns_a=1.1.1.1 ;; esac
    case "$dns_b" in ''|127.*) dns_b=8.8.8.8 ;; esac
  fi
  ip rule add pref "$return_rule_priority" to "${subnet}/24" lookup "$route_table" >> "$LOG_PATH" 2>&1 || fail_start routing return_policy_rule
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

  printf 'runtime_owner=%s\nowner=%s\nsession_token=%s\nifname=%s\nsubnet=%s\nphone_ip=%s\ncomputer_ip=%s\ndhcp=%s\nmode=%s\negress=%s\nroute_table=%s\nrule_priority=%s\nreturn_rule_priority=%s\ndefault_gateway=%s\nold_forward=%s\n' \
    "$OWNER" "$owner" "$session_token" "$ifname" "$subnet" "$phone_ip" "$computer_ip" "$dhcp" "$mode" "$egress" "$route_table" "$rule_priority" "$return_rule_priority" "$default_gateway" "$old_forward" > "$STATE_PATH"
  log_stage verify ok
}

case "${1-}" in
  start) shift; start_runtime "$@" ;;
  stop) stop_runtime ;;
  status) [ -r "$STATE_PATH" ] && cat "$STATE_PATH" ;;
  *) printf 'usage: %s start|stop|status\n' "$0" >&2; exit 2 ;;
esac
