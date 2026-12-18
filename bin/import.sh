#!/usr/bin/env bash
# Imports a WireGuard .conf into NetworkManager and turns NetworkManager's own
# autoconnect off: the plugin connects once Wi-Fi/Ethernet is up instead, so a
# tunnel that routes DNS never starts before the network and swallows lookups.
#   import.sh <file.conf>   import that file
#   import.sh --pick        ask for the file with a file chooser (zenity)
# Prints the new profile's name on success; errors go to stderr.
set -u
export LC_ALL=C

file=${1:-}
if [ "$file" = --pick ]; then
  command -v zenity >/dev/null 2>&1 || { echo "zenity is not installed" >&2; exit 2; }
  file=$(zenity --file-selection --title="WireGuard" --file-filter='WireGuard (*.conf) | *.conf' 2>/dev/null) || exit 3
fi

[ -n "$file" ] || { echo "no file given" >&2; exit 2; }
[ -f "$file" ] && [ -r "$file" ] || { echo "cannot read $file" >&2; exit 2; }
case "$file" in *.conf) ;; *) echo "not a .conf file" >&2; exit 2 ;; esac

# NetworkManager names the profile and the interface after the file, and an
# interface name is at most 15 characters from a small set.
name=$(basename -- "$file" .conf)
if ! [[ "$name" =~ ^[A-Za-z0-9_=+.-]{1,15}$ ]]; then
  echo "rename the file: interface names are 1-15 letters, digits or _=+.- (got \"$name\")" >&2
  exit 2
fi

out=$(timeout 30 nmcli connection import type wireguard file "$file" 2>&1) || { echo "$out" >&2; exit 1; }
uuid=$(grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' <<<"$out" | head -1)

# The import itself succeeded; make sure the autoconnect safeguard holds and
# say so plainly when it does not (exit 4: imported, but needs a manual step).
partial() {
  echo "imported \"$name\", but NetworkManager autoconnect could not be turned off: run" \
       "nmcli connection modify \"$name\" connection.autoconnect no" >&2
  exit 4
}
[ -n "$uuid" ] || partial
timeout 10 nmcli connection modify uuid "$uuid" connection.autoconnect no >/dev/null 2>&1 || partial
[ "$(timeout 10 nmcli -g connection.autoconnect connection show uuid "$uuid" 2>/dev/null)" = no ] || partial
printf '%s\n' "$name"
