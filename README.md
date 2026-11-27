# Wifi Admin

<img src="Icon/icon_1024.png" width="96" align="right" alt="Wifi Admin icon">

A small macOS menu bar app that watches your Wi‑Fi network and tells you when:

- **a new device joins** the network (with its manufacturer when it can be identified)
- **the internet goes down**, and whether the problem is your Wi‑Fi/router or your internet provider
- **the internet comes back**, and how long it was down
- **the internet is really slow** (download below a limit, or latency above one)

<p align="center">
  <img src="docs/overview-dark.png" width="360" alt="Wifi Admin panel, Overview tab, dark mode">
  <img src="docs/devices-light.png" width="360" alt="Wifi Admin panel, Devices tab with vendor names, light mode">
</p>

The menu bar panel shows live latency, download speed, router response time, every device on the
network, an activity log and settings, in a compact animated layout that follows the system's light
or dark appearance.

## Requirements

- macOS 13 Ventura or later
- Swift 5.9+ (Xcode or the Command Line Tools)

## Build and install

```bash
./build.sh            # builds "Wifi Admin.app" in this folder
./build.sh install    # builds, replaces /Applications/Wifi Admin.app and relaunches it
```

On first launch macOS asks for **Local Network** access (needed to see other devices) and permission
to show **notifications**. The app adds itself to Login Items on first run; turn that off in the
panel's Settings tab or in System Settings → General → Login Items.

## How it works

| What | How | Default interval |
|---|---|---|
| Internet check | HTTP probes to `captive.apple.com` and `1.1.1.1`; two failures in a row = down | 20 s |
| Router check | `ping` to the default gateway | 20 s |
| Speed test | Timed download from Cloudflare, with Hetzner and OVH as fallbacks (stops at 15 MB or 10 s) | 15 min |
| Device scan | A tiny UDP packet to every address on the subnet, then the kernel ARP table is read | 60 s |
| Vendor names | IEEE OUI registry, downloaded once and refreshed every 30 days; lookups are local | — |

Slow alerts are sent at most once every 30 minutes. All intervals and limits can be changed in the
Settings tab.

Devices with **private (randomised) addresses**, which most phones use, have no manufacturer to look
up; give them a name from the row's ⋯ menu.

## Data

Everything stays on your Mac, in `~/Library/Application Support/WifiAdmin/`:

- `devices.json` — devices seen, with your names and trusted flags
- `oui.csv` — cached IEEE vendor list

## Screenshots

The images above use made-up sample data. To regenerate them after changing the UI:

```bash
swift build -c release
.build/release/WifiAdmin --snapshot docs/shots
```

## Project layout

```
Sources/WifiAdmin/
  App.swift           menu bar panel UI and animations
  Monitor.swift       checks, alerts and device tracking
  NetworkTools.swift  network info, ARP scan, ping, speed test
  Vendors.swift       MAC address → manufacturer lookup
  Notifier.swift      macOS notifications
  Snapshot.swift      --snapshot mode: renders the panel with sample data for docs
Icon/                 app icon source (make_icon.swift) and packer (make_icns.sh)
build.sh              builds the .app bundle
```

## License

MIT — see [LICENSE](LICENSE).
