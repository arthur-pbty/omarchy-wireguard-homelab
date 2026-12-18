#!/usr/bin/env bash
# Prints one JSON object describing every NetworkManager WireGuard profile.
# No root needed: everything comes from nmcli and /sys/class/net.
#   status.sh [probe-host] [profile-name]
# probe-host: address pinged through the tunnel to check the homelab answers.
#   Blank uses the first DNS server of the selected profile.
# profile-name: the profile the widget controls. Blank selects the active
#   profile, else the first one (the same rule as Wg.primary in the widget).
set -u
export LC_ALL=C
probe=${1:-}
wanted=${2:-}

json_conns='[]'
while IFS= read -r line; do
  # nmcli -t escapes ':' in values as '\:'; names cannot contain newlines.
  uuid=${line##*:}
  rest=${line%:*}
  active=${rest##*:}
  rest=${rest%:*}
  type=${rest##*:}
  name=${rest%:*}
  name=${name//\\:/:}
  [ "$type" = wireguard ] || continue

  mapfile -t f < <(timeout 10 nmcli -g wireguard.peers,ipv4.addresses,ipv4.dns,connection.interface-name,connection.autoconnect con show uuid "$uuid" 2>/dev/null)
  peers=${f[0]:-}; addr=${f[1]:-}; dns=${f[2]:-}; ifname=${f[3]:-}; auto=${f[4]:-}
  endpoint=$(sed -n 's/.*endpoint=\([^ ]*\).*/\1/p' <<<"$peers" | head -1)
  endpoint=${endpoint//\\:/:}
  allowed=$(sed -n 's/.*allowed-ips=\([^ ]*\).*/\1/p' <<<"$peers" | head -1)
  [ -n "$ifname" ] || ifname=$name

  rx=0; tx=0; dev=""
  if [ "$active" = yes ] && [ -r "/sys/class/net/$ifname/statistics/rx_bytes" ]; then
    dev=$ifname
    rx=$(<"/sys/class/net/$ifname/statistics/rx_bytes")
    tx=$(<"/sys/class/net/$ifname/statistics/tx_bytes")
  fi

  json_conns=$(jq -c --arg name "$name" --arg uuid "$uuid" --arg active "$active" \
    --arg dev "$dev" --arg addr "$addr" --arg dns "$dns" --arg endpoint "$endpoint" \
    --arg allowed "$allowed" --arg auto "$auto" --argjson rx "$rx" --argjson tx "$tx" \
    '. + [{name:$name, uuid:$uuid, active:($active=="yes"), device:$dev,
           address:($addr|split(",")|map(select(.!=""))),
           dns:($dns|split(",")|map(select(.!=""))),
           endpoint:$endpoint,
           allowedIps:($allowed|split(";")|map(select(.!=""))),
           autoconnect:($auto=="yes"), rx:$rx, tx:$tx}]' <<<"$json_conns")
done < <(timeout 10 nmcli -t -f NAME,TYPE,ACTIVE,UUID con show 2>/dev/null)

# Reachability of the selected profile, through its own interface only.
# The result is "unknown" (null) unless the tunnel is up, its interface
# exists, and the kernel routes the probe host through that interface.
sel=$(jq -c --arg w "$wanted" '
  (if $w != "" then map(select(.name == $w))[0] else null end)
  // map(select(.active))[0] // .[0] // empty' <<<"$json_conns")
dev=$(jq -r '.device // empty' <<<"${sel:-null}")
target=$probe
[ -n "$target" ] || target=$(jq -r '.dns[0] // empty' <<<"${sel:-null}")
latency=null
reachable=null
if [ -n "$dev" ] && [ -n "$target" ] && [[ "$target" =~ ^[A-Za-z0-9.:-]+$ ]] \
   && [ -e "/sys/class/net/$dev" ] \
   && timeout 5 ip route get "$target" 2>/dev/null | head -1 | grep -qw "dev $dev"; then
  out=$(timeout 5 ping -n -c1 -W2 -I "$dev" -- "$target" 2>/dev/null)
  case $? in
    0) reachable=true
       latency=$(sed -n 's/.*time=\([0-9.]*\).*/\1/p' <<<"$out" | head -1)
       [ -n "$latency" ] || latency=null ;;
    1) reachable=false ;;     # sent, no reply
    *) reachable=null ;;      # could not send: unknown, never "down"
  esac
fi

# Is a real uplink (wifi or ethernet) connected? The tunnel is only brought up
# automatically once one is, so the endpoint name resolves.
uplink=false
if timeout 10 nmcli -t -f TYPE,STATE device 2>/dev/null | grep -qE '^(wifi|ethernet):connected'; then uplink=true; fi

jq -n -c --argjson uplink "$uplink" --argjson conns "$json_conns" --arg probe "$target" \
  --argjson reachable "$reachable" --argjson latency "$latency" \
  '{uplink:$uplink, connections:$conns, probe:$probe, reachable:$reachable, latencyMs:$latency}'
