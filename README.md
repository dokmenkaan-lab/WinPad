# WinPad — Windows 11 Workstation for iPad (Built From Scratch with Built-In JIT)

🌐 **Project Website & Setup Guide:** https://dokmenkaan-lab.github.io/WinPad/

**WinPad** is a completely custom iPadOS SwiftUI app built from scratch (`WinPad.xcodeproj` via XcodeGen) for running **Windows 11 ARM64** on the **A16 iPad (iPadOS 27.2)** and sideloaded with **AltStore**.

* **100% Original UI & App Code:** Custom Fluent-inspired glass Command Deck, single-screen Windows 11 ARM64 Studio, custom Metal display console, Direct Touch / Trackpad toggle, and one-tap Windows macros (`Win`, `Ctrl+Alt+Del`, `Shift+F10`, `OOBE\BYPASSNRO` auto-typer).
* **True Built-In JIT (`StikJIT`):** Embeds `StikJIT.framework` inside an out-of-process helper extension (`WinPadJITHelper.appex`). Import your pairing file directly inside WinPad, turn on **LocalDevVPN**, and WinPad attaches, mounts DDI if needed, and blesses QEMU's JIT cache automatically inside the app—without needing StikDebug installed. (External StikDebug remains available as an optional fallback in JIT Center.)
* **ARM64 Virtual Hardware Engine:** Powered by `qemu-aarch64-softmmu`, `CocoaSpice` Metal renderer, and `swtpm` TPM 2.0 + UEFI Secure Boot (`NVMe` disk + `USB 3.0` ISO so Windows 11 Setup recognizes drives out of the box).

---

## 1. Install on your iPad (AltStore)
| App | Where to get it | Purpose |
|---|---|---|
| **WinPad.ipa** | Safari → [Releases](https://github.com/dokmenkaan-lab/WinPad/releases) → Share → **AltStore** | Main Windows 11 VM app (includes built-in `WinPadJITHelper`) |
| **LocalDevVPN** | App Store (free) | Loopback tunnel for Built-In JIT |

> A free Apple ID allows 3 signed apps (refreshed every 7 days in AltStore). WinPad uses 2 of your 10 weekly App IDs (`WinPad` + `WinPadJITHelper`).

## 2. One-Time Built-In JIT Setup
1. **Settings → Privacy & Security → Developer Mode → On**, then restart the iPad.
2. Create your device **pairing file** on PC using `iloader` or `idevice_pair` (`.mobiledevicepairing` / `.plist`).
3. Open **WinPad → Setup JIT (JIT Center)**:
   * Tap **Import Pairing File** and select your `.mobiledevicepairing` / `.plist` file (or copy `pairingFile.plist` into `WinPad/StikJIT/` via Finder/Files).
   * Turn ON **LocalDevVPN**.
   * Tap **Prepare Device & Mount DDI** once to verify reachability and cache the Developer Disk Image.

## 3. Boot Windows 11 ARM64
1. Download the **Windows 11 ARM64 ISO** from Microsoft (or Tiny11 ARM64) into Files on your iPad.
2. In WinPad, tap **+ New PC**: pick your ISO, leave RAM at **4096 MB** (safe for 6 GB A16 iPad), **4 CPU cores**, **64 GB** sparse NVMe disk, **TPM 2.0**, and **UEFI Secure Boot** enabled.
3. Make sure **LocalDevVPN** is ON, then tap **Boot Windows 11**.
4. During Windows Setup when asked for network, tap **Win Keys → Type `OOBE\BYPASSNRO` + Enter** from WinPad's floating Action Dock to continue with a local account.

## Repository Layout
```text
Shared/               Shared IPC protocol between WinPad and WinPadJITHelper
WinPad/               Original SwiftUI app, JIT manager, VM store, Metal console, QEMU/SPICE bridge
WinPadJITHelper/      Out-of-process NSExtension embedding StikJIT for built-in TXM JIT blessing
scripts/              Icon generator, ARM64 sysroot stager, StikJIT 64-bit patcher, IPA packager
docs/                 Live GitHub Pages site (https://dokmenkaan-lab.github.io/WinPad/)
.github/workflows/    CI workflows for building WinPad.ipa and deploying GitHub Pages
project.yml           XcodeGen manifest generating WinPad.xcodeproj
```
