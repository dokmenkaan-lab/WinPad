# WinPad: Windows 11 on iPad, with built-in JIT

🌐 **Project Website & Interactive Setup Guide:** https://dokmenkaan-lab.github.io/WinPad/

WinPad is a UTM-based virtual machine app for iPad. It is built for the **A16 iPad on iPadOS 27.2** and installed with **AltStore**.

* **Engine:** UTM `v5.0.9-2` (QEMU, TCG JIT emulator), ARM64 guest support, UEFI, TPM 2.0, Secure Boot keys
* **Built-in JIT:** When WinPad starts without JIT, it automatically hands off to StikDebug through `stikjit://enable-jit?bundle-id=<WinPad's bundle id>`. StikDebug relaunches WinPad with a debugger attached and JIT turned on. There's nothing to tap.
* **Build:** GitHub Actions builds `WinPad.ipa`. You don't need a Mac.

> iOS only allows JIT in an app while a debugger is attached; no sideloaded app can switch it on by itself.
> WinPad uses StikDebug, an on-device debugger, to do this without a PC.

---

## 1. Build the IPA (one time, about 2 to 4 hours)
1. On github.com, create a new **public** repository called `WinPad`. macOS build minutes are free only for public repos.
2. Upload the contents of this folder, including the hidden `.github` folder. In the repo, use **Add file → Upload files** and drag in everything.
3. Open **Actions → Build WinPad (iOS) → Run workflow**.
4. When it finishes, open the **Releases** page and download `WinPad.ipa`. It's also attached to the run as an artifact.

Later builds reuse the cached QEMU build and take about 30 to 45 minutes.

## 2. Install the apps on the iPad
| App | Where to get it | Purpose |
|---|---|---|
| **WinPad.ipa** | Safari → your Releases page → Share → **AltStore** | The VM app |
| **StikDebug** | stikdebug.xyz (IPA) → install with AltStore | On-device JIT enabler |
| **LocalDevVPN** | App Store (free) | Loopback tunnel that StikDebug needs |

> A free Apple ID allows 3 sideloaded apps, and you have to refresh them every 7 days in AltStore.
> WinPad includes a helper extension, so it uses 2 of your 10 weekly App IDs.

### One-time JIT setup
1. **Settings → Privacy & Security → Developer Mode → On**, then reboot.
2. Create a **pairing file**. On your PC, use AltServer/iloader or `idevice_pair`, following StikDebug's guide. Then import it into StikDebug.
3. Turn on LocalDevVPN, open StikDebug once and let it mount the Developer Disk Image.
4. iOS 26 and later on an A16 (TXM): in StikDebug, check that the **UTM** JIT script is assigned to WinPad. AltStore renames the bundle id to something like `com.utmapp.UTM.XXXXXXXX`, so you may have to pick it by hand.

### Every launch
Turn on LocalDevVPN, then open **WinPad**. WinPad jumps to StikDebug, which relaunches it with JIT. Then go ahead and create or start your VM.

## 3. Create the Windows 11 VM
1. Get the **Windows 11 ARM64 ISO** from Microsoft's site ("Download Windows 11 for Arm"). For a lighter install, use a Tiny11 ARM64 build. Copy it to Files on the iPad.
2. In WinPad: **+ → Emulate → Windows**, check **Install Windows 10 or higher**, and pick the ISO.
3. Hardware:
   * Architecture **ARM64 (aarch64)**, system **virt**
   * Memory: **4096 MB**. The A16 iPad has 6 GB, so don't go higher or iPadOS will kill the app.
   * CPU cores: **4**
   * Storage: **40 to 64 GB**. Make sure the iPad has free space for it.
   * UEFI, TPM and Secure Boot: leave them on. They're the wizard's defaults for Windows 10+.
4. Install Windows. When Setup asks for network, press **Shift+F10** and run `OOBE\BYPASSNRO` to skip the online account. After it boots, install **UTM Guest Tools** (the wizard mounts them) to get display, network and clipboard drivers.

### Performance tips
* Expect it to be slow: setup can take 1 to 2 hours and the desktop will feel sluggish. Everything is emulated because the iPad has no hypervisor.
* Turn off animations, transparency, Search indexing and Windows Update while installing.
* Keep WinPad in the foreground and the iPad plugged in.

## Troubleshooting
| Symptom | Fix |
|---|---|
| "JIT could not be enabled automatically" | Turn on LocalDevVPN, open StikDebug and check that the pairing file and DDI are OK, then reopen WinPad |
| "WinPad needs StikDebug…" | StikDebug isn't installed |
| App crashes as soon as the VM starts | Lower the RAM to 3072 MB, or the StikDebug script isn't assigned to WinPad |
| Turn off auto-JIT | Shortcuts or a defaults editor: set `WinPadAutoJIT` = false |
| Build fails at "Apply WinPad patches" | UTM changed upstream. Keep `UTM_REF` pinned to `v5.0.9-2` |

## Layout
```
.github/workflows/build.yml   CI: build QEMU sysroot, patch UTM, build and package WinPad.ipa
.github/workflows/pages.yml   CI: deploy the docs/ website to GitHub Pages
docs/                         WinPad project website (https://dokmenkaan-lab.github.io/WinPad/)
patches/apply_patches.py      WinPad changes (built-in JIT handoff), applied with anchor checks
```

Licence: UTM is Apache-2.0, and QEMU is GPL-2.0. Keep this repo public and keep those licences.
