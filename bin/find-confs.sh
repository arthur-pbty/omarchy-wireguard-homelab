#!/usr/bin/env bash
# Lists WireGuard config files that could be imported, one JSON object.
# Looks only at the top level of the download folder, the home folder and
# ~/.config/wireguard, and only at *.conf files that contain an [Interface]
# section with a PrivateKey. Never prints file contents.
set -u
export LC_ALL=C

dl=$(xdg-user-dir DOWNLOAD 2>/dev/null)
[ -n "$dl" ] && [ "$dl" != "$HOME" ] || dl="$HOME/Downloads"

known=$(timeout 10 nmcli -t -f NAME,TYPE con show 2>/dev/null | sed -n 's/:wireguard$//p')
# Addresses already used by a profile: the same config imported under another name.
known_addr=$(while IFS= read -r n; do
  [ -n "$n" ] && timeout 10 nmcli -g ipv4.addresses con show id "$n" 2>/dev/null | tr ',' '\n'
done <<<"$known" | sed 's/[[:space:]]//g' | grep -v '^$')

files=()
for dir in "$dl" "$HOME" "$HOME/.config/wireguard"; do
  [ -d "$dir" ] || continue
  while IFS= read -r -d '' f; do
    [ -f "$f" ] && [ -r "$f" ] || continue
    [ "$(stat -c %s -- "$f")" -le 65536 ] || continue
    grep -q '^[[:space:]]*\[Interface\]' -- "$f" || continue
    grep -qi '^[[:space:]]*PrivateKey[[:space:]]*=' -- "$f" || continue
    name=$(basename -- "$f" .conf)
    grep -qxF -- "$name" <<<"$known" && continue
    addr=$(sed -n 's/^[[:space:]]*Address[[:space:]]*=[[:space:]]*//Ip' -- "$f" | head -1 | cut -d, -f1 | tr -d '[:space:]')
    [ -n "$addr" ] && [ -n "$known_addr" ] && grep -qxF -- "$addr" <<<"$known_addr" && continue
    files+=("$f")
  done < <(find "$dir" -maxdepth 1 -type f -name '*.conf' -print0 2>/dev/null)
done

picker=false
command -v zenity >/dev/null 2>&1 && picker=true

printf '%s\0' "${files[@]}" | head -z -n 10 \
  | jq -R -s -c --argjson picker "$picker" \
      '{picker:$picker, files:(split("\u0000")|map(select(.!=""))|unique)}'
