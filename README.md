# GravitySSH iOS

iOS / iPadOS client for **GravitySSH** (`v2.5.0`, `iOS 16.0+`, Universal iPhone & iPad), featuring 4 built-in themes (`深空暗夜`, `白灰极简`, `苹果玻璃`, `青花翠绿`), SSH/SFTP management, port forwarding tunnels, quick VPS ops, session proxy acceleration & remote script download, regional access control (`setip`), global proxy & Docker proxy update, batch execution, local vault snapshots, host monitoring, local vault lock, and multi-device sync across Windows, macOS, Android, and iOS.

## Installation
Download `GravitySSH-iOS-v2.5.0-release.ipa` (or `GravitySSH-iOS-v2.5.0-unsigned.ipa` for TrollStore / AltStore / SideStore / Sideloadly) from [GitHub Releases](https://github.com/yellowdking/GravitySSH-iOS/releases/latest).

## Key Features
- **Local Vault**: Keychain-bound local vault + optional Face ID / Touch ID & Master Password lock.
- **Multi-Device Sync**: Paired device push, offline inbox, QR code & 8-char room transfer over default or self-hosted relay.
- **SSH & Terminal**: Multi-tab CoreText VT100/xterm-256color terminal, Touchpad cursor engine, Ed25519 / RSA-4096 key generator & deployer, IPv6 + Jump Host & SOCKS5/HTTP proxy, Paste Guard, Keyword Highlighting, and Autocomplete.
- **SFTP File Manager**: Directory browsing, multi-file upload/download, inline UTF-8 editor (<= 1 MB), archive pack/extract, and octal permissions.
- **Host Monitor & Templates**: Real-time RTT/CPU/RAM/Disk/Net/Load/GPU strip, shortcuts, and built-in Linux ops presets.

## Self-Hosted Sync Relay (Optional)
```bash
docker run --rm -v synctool_data:/data bbplin/synctool:latest init --public-host <公网IP>
docker run -d --name synctool-relay --restart unless-stopped -p 54843:54843 -e SYNCTOOL_SPOOL_EPHEMERAL_WRAP=true -v synctool_data:/data bbplin/synctool:latest
```

## Build (macOS / Xcode 16)
```bash
bash scripts/build_xcframework.sh
python3 scripts/gen_ios_icons.py
xcodegen generate
xcodebuild test -project GravitySSH.xcodeproj -scheme GravitySSH -destination "platform=iOS Simulator,name=iPhone 16" CODE_SIGNING_ALLOWED=NO
```
