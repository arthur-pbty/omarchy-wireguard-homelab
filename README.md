# WireGuard Homelab for Omarchy

A bar widget for reaching your homelab over WireGuard, built on NetworkManager
profiles. It keeps the tunnel up without getting in the way: it connects once
Wi-Fi or Ethernet is up, checks that the homelab actually answers, and restarts
a tunnel that is stuck on an old address.

![WireGuard Homelab card](preview.png)

## Features

- **Status in the bar**: a shield that is filled when connected, an outline when
  disconnected, and a red alert when the tunnel is up but the homelab host does
  not answer.
- **Right click** connects or disconnects. **Left click** opens a card with:
  - the homelab host's ping, sent through the profile's own interface (shown as
    unknown when the host is not routed through the tunnel), your tunnel address, the server, routed networks and DNS
    (click the address or server to copy it);
  - total traffic and a **live speed graph** over the last 5 minutes
    (hover it to read any moment);
  - your other WireGuard profiles, each with its own switch;
  - **import of `.conf` files** found in your Downloads folder, home folder or
    `~/.config/wireguard`, or picked with *Browse…*.
- **Connects automatically** as soon as Wi-Fi or Ethernet is connected, and
  never before. A disconnect you make yourself is respected until you connect
  again or log in again.
- **Restarts a dead tunnel**. WireGuard resolves the server name only when the
  tunnel comes up, so after a dynamic-DNS change it stays "connected" to an old
  address. When the homelab host has not answered for 90 seconds (configurable),
  the profile is restarted. Restarts that do not help back off, up to 30 minutes
  apart.
- **Notifications** when the tunnel drops or comes up on its own, when it is
  restarted, and when the homelab answers again.
- English and French. No root, no daemon, no network access other than the ping
  through your own tunnel.

## Requirements

- NetworkManager with WireGuard support (`nmcli`), standard on Omarchy.
- `jq`, `ping` (iputils) and `timeout` (coreutils), standard on Omarchy.
- Optional: `zenity`, for the *Browse…* file chooser. Without it, the card still
  lists the `.conf` files it finds.

## Install

From the marketplace, or with:

```sh
omarchy plugin add https://github.com/arthur-pbty/omarchy-wireguard-homelab --enable
```

Then import a WireGuard config: put the `.conf` file in your Downloads folder,
open the card and press **Import**. Or from a terminal:

```sh
nmcli connection import type wireguard file ~/Downloads/home.conf
nmcli connection modify home connection.autoconnect no
```

The file name becomes the profile and interface name, so it must be 1 to 15
characters from letters, digits and `_=+.-`. Once imported you can delete the
`.conf` file: NetworkManager keeps its own copy.

### Why the plugin turns NetworkManager's autoconnect off

A tunnel that sends DNS to the homelab (`DNS =` in the config) and is started by
NetworkManager at boot comes up before Wi-Fi. It cannot resolve its own server
name, yet it already captures every DNS lookup, so nothing on the machine can
resolve anything. The plugin's importer turns NetworkManager's autoconnect off,
and the plugin itself connects once a real network is up.

## Settings

Setup > Bar > WireGuard Homelab:

| Setting | Default | |
| --- | --- | --- |
| WireGuard profile | active, else first | Profile the icon controls |
| Homelab host to ping | the profile's DNS server | Checked through the tunnel |
| Refresh interval | 15 s | 2 s while the card is open |
| Text next to the icon | none | `none`, `name` or `latency` |
| Connect automatically | On | Once Wi-Fi or Ethernet is up |
| Restart a dead tunnel after | 90 s | `0` turns it off |
| Notifications | On | |

## Keyboard and scripts

```sh
omarchy-shell arthur-pbty.wireguard toggle   # also up, down, open, close, status
```

For example in `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + ALT + V", "Toggle WireGuard", "omarchy-shell arthur-pbty.wireguard toggle")
```

## Remove

```sh
omarchy plugin remove arthur-pbty.wireguard
```

Your NetworkManager profiles stay. Delete one with
`nmcli connection delete <name>` if you no longer need it.

## Development

```sh
node test/run.js
omarchy agent look plugin . --set previewFile=test/connected.json
omarchy agent look plugin . --set previewFile=test/degraded.json
```

## License

MIT
