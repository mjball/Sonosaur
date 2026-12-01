# Sonosaur 🦕🔊

> The old Sonos app is extinct. Long live the tiny menu-bar dino.

A native macOS menu bar app that shows one volume slider per Sonos device on your local network. No cloud. No login. No dinosaur of an official app.

## What it does

Click the dino icon in your menu bar → see every Sonos room with a live volume slider. Drag a slider → that speaker changes volume within ~1 second. Works over your LAN directly via the Sonos UPnP/SOAP interface on port 1400 — nothing leaves your home network.

![Sonosaur screenshot](screenshot.png)

## Install

```bash
tmp=$(mktemp -d) && gh release download -R mjball/Sonosaur --pattern 'Sonosaur.app.zip' --dir "$tmp" && unzip -qo "$tmp/Sonosaur.app.zip" -d /Applications && xattr -cr /Applications/Sonosaur.app && open /Applications/Sonosaur.app && rm -rf "$tmp"
```

Or manually: download `Sonosaur.app.zip` from [Releases](https://github.com/mjball/Sonosaur/releases), double-click to extract, drag to `/Applications`, then:

```bash
xattr -cr /Applications/Sonosaur.app && open /Applications/Sonosaur.app
```

> `xattr -cr` removes the macOS quarantine flag that blocks unsigned apps downloaded from the internet.

## Requirements

- macOS 13.0+
- Sonos players on the same LAN subnet

## How it works

- **Discovery**: reads the kernel ARP table (via `sysctl`) to get all recently-seen LAN hosts, fires `ZoneGroupTopology` at them concurrently — finds and enumerates the whole household in one round trip. Caches IPs in `UserDefaults` so relaunch is instant.
- **Home networks only**: the 5-minute refresh sweeps only networks whose router has had speakers before. At launch, Sonosaur also sweeps the subnet it last found speakers on, or, before any speakers have been found, any network of 1,022 addresses or fewer. The Refresh button sweeps any network of 1,022 addresses or fewer, which is how Sonosaur learns a new home. It never sweeps bigger networks, so it stays quiet at the office.
- **Local Network permission**: on macOS 15 and later, Sonosaur needs Privacy & Security › Local Network. If macOS is blocking it, the popover says so instead of reporting that no speakers were found.
- **No SSDP**: avoids multicast (requires an Apple provisioning entitlement). Pure unicast.
- **Volume control**: `RenderingControl#SetVolume` SOAP call to port 1400 on each device, debounced during slider drags.
- **Background refresh**: re-discovers devices every 5 minutes silently.
- **Launch at login**: toggle in the footer of the popover.

## Build from source

Requires Xcode 15+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
xcodegen generate
open Sonosaur.xcodeproj   # ⌘R to run
```

## Release

```bash
./Scripts/build-release.sh --release v0.2.0
```

Builds a Release `.app`, packages it as `Sonosaur.app.zip`, and publishes to GitHub Releases. The app is unsigned unless you set `SIGN_IDENTITY` (and, to notarize, `NOTARY_PROFILE`) — see the top of the script. Signing with a Developer ID keeps the Local Network permission attached across updates; macOS can lose track of an unsigned app's permission when a new build replaces it. For unsigned builds, see install instructions above for the `xattr` step.
