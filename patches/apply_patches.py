#!/usr/bin/env python3
"""
WinPad patcher: applies WinPad changes on top of a pristine UTM source tree.

Usage: python3 apply_patches.py <path-to-UTM-source>

Every patch is an exact-anchor text replacement. If an anchor is missing
(e.g. UTM changed upstream), the script fails loudly instead of producing
a broken build. Pin UTM_REF in the workflow to a tested tag.
"""
import pathlib
import sys

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "utm").resolve()
MARKER = "WINPAD_PATCHED"


def patch(rel_path: str, anchor: str, replacement: str, *, count: int = 1) -> None:
    path = ROOT / rel_path
    text = path.read_text(encoding="utf-8")
    if MARKER in text and replacement in text:
        print(f"[skip] {rel_path}: already patched")
        return
    found = text.count(anchor)
    if found != count:
        sys.exit(f"[FAIL] {rel_path}: expected {count} anchor match(es), found {found}.\n"
                 f"Anchor:\n{anchor}")
    path.write_text(text.replace(anchor, replacement), encoding="utf-8")
    print(f"[ok]   {rel_path}")


def append(rel_path: str, block: str) -> None:
    path = ROOT / rel_path
    text = path.read_text(encoding="utf-8")
    if MARKER in text:
        print(f"[skip] {rel_path}: already patched")
        return
    path.write_text(text.rstrip("\n") + "\n" + block, encoding="utf-8")
    print(f"[ok]   {rel_path} (appended)")


# ---------------------------------------------------------------------------
# 1. Built-in JIT: on launch, if JIT is not active, automatically hand off to
#    StikDebug (on-device debugger) which relaunches WinPad with JIT enabled.
# ---------------------------------------------------------------------------
patch(
    "Platform/Shared/ContentView.swift",
    anchor=(
        "                data.busyWorkAsync {\n"
        "                    let jitStreamerAttach = UserDefaults.standard.bool(forKey: \"JitStreamerAttach\")\n"
    ),
    replacement=(
        "                data.busyWorkAsync {\n"
        "                    // WINPAD_PATCHED: built-in on-device JIT enabler\n"
        "                    if try await data.winPadRequestBuiltInJIT() {\n"
        "                        return\n"
        "                    }\n"
        "                    let jitStreamerAttach = UserDefaults.standard.bool(forKey: \"JitStreamerAttach\")\n"
    ),
)

append(
    "Platform/UTMData.swift",
    r'''
// MARK: - WinPad built-in JIT (WINPAD_PATCHED)

#if (os(iOS) || os(visionOS)) && WITH_JIT
extension UTMData {
    private static let winPadLastHandoffKey = "WinPadLastJITHandoff"
    private static let winPadAutoJITKey = "WinPadAutoJIT"
    /// Seconds within which a second cold launch without JIT means the handoff failed
    private static let winPadRetryWindow: TimeInterval = 90

    /// Asks the on-device debugger (StikDebug) to relaunch this app with JIT enabled.
    ///
    /// Returns `true` if the handoff was started (StikDebug will relaunch us), `false` if the
    /// feature is disabled and the caller should try other JIT methods.
    func winPadRequestBuiltInJIT() async throws -> Bool {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: Self.winPadAutoJITKey) as? Bool ?? true
        guard enabled, let bundleId = Bundle.main.bundleIdentifier else {
            return false
        }
        let now = Date().timeIntervalSince1970
        let last = defaults.double(forKey: Self.winPadLastHandoffKey)
        if last > 0 && now - last < Self.winPadRetryWindow {
            // we came back without a debugger attached: don't loop forever
            defaults.set(0, forKey: Self.winPadLastHandoffKey)
            throw NSLocalizedString("JIT could not be enabled automatically.\n\n1. Turn on LocalDevVPN.\n2. Open StikDebug and make sure the pairing file is imported and the Developer Disk Image is mounted.\n3. Reopen WinPad.\n\nOn iOS 26+ make sure StikDebug has the UTM JIT script assigned to WinPad.", comment: "WinPad")
        }
        var components = URLComponents()
        components.scheme = "stikjit"
        components.host = "enable-jit"
        components.queryItems = [URLQueryItem(name: "bundle-id", value: bundleId)]
        guard let url = components.url else {
            return false
        }
        defaults.set(now, forKey: Self.winPadLastHandoffKey)
        logger.info("WinPad: requesting JIT from StikDebug for \(bundleId)")
        let opened = await UIApplication.shared.open(url)
        if !opened {
            defaults.set(0, forKey: Self.winPadLastHandoffKey)
            throw NSLocalizedString("WinPad needs StikDebug to enable JIT on this device. Install StikDebug with AltStore, import your pairing file, turn on LocalDevVPN and reopen WinPad.", comment: "WinPad")
        }
        return true
    }
}
#endif
''',
)

# ---------------------------------------------------------------------------
# 2. Xcode 26.6 / iPhoneOS26.5 SDK compatibility (macos-26 GitHub runners):
#    UTM v5.0.9-2 uses three iOS 27 SDK APIs outside its canImport(_version:)
#    guards. Guard them with the same SwiftUI _version check used elsewhere in
#    UTM so the iOS 26 SDK falls back to its existing `else` branches.
# ---------------------------------------------------------------------------
patch(
    "Platform/iOS/UTMExternalSceneDelegate.swift",
    anchor=(
        "        if #available(iOS 27, *) {\n"
        "            sceneAccessory {\n"
        "                ExternalNonInteractiveAccessory {\n"
        "                    UTMSingleWindowView()\n"
        "                }\n"
        "            }\n"
        "        } else {\n"
        "            self\n"
        "        }\n"
    ),
    replacement=(
        "        // WINPAD_PATCHED: guard iOS 27 SDK API when building with Xcode 26.6\n"
        "        #if canImport(SwiftUI, _version: 8.0.85)\n"
        "        if #available(iOS 27, *) {\n"
        "            sceneAccessory {\n"
        "                ExternalNonInteractiveAccessory {\n"
        "                    UTMSingleWindowView()\n"
        "                }\n"
        "            }\n"
        "        } else {\n"
        "            self\n"
        "        }\n"
        "        #else\n"
        "        self\n"
        "        #endif\n"
    ),
)

patch(
    "Platform/iOS/VMWindowView.swift",
    anchor=(
        "        if #available(iOS 27, *) {\n"
        "            content.dismissalConfirmationDialog(\"This virtual machine is still running.\", shouldPresent: isLastWindowOfRunningVM) {\n"
        "                Button(\"Stop\", role: .destructive) {\n"
        "                    session.powerDown()\n"
        "                }\n"
        "            } message: {\n"
        "                Text(\"Closing the window stops the virtual machine. Any unsaved changes will be lost.\")\n"
        "            }\n"
        "        } else {\n"
        "            content\n"
        "        }\n"
    ),
    replacement=(
        "        // WINPAD_PATCHED: guard iOS 27 SDK API when building with Xcode 26.6\n"
        "        #if canImport(SwiftUI, _version: 8.0.85)\n"
        "        if #available(iOS 27, *) {\n"
        "            content.dismissalConfirmationDialog(\"This virtual machine is still running.\", shouldPresent: isLastWindowOfRunningVM) {\n"
        "                Button(\"Stop\", role: .destructive) {\n"
        "                    session.powerDown()\n"
        "                }\n"
        "            } message: {\n"
        "                Text(\"Closing the window stops the virtual machine. Any unsaved changes will be lost.\")\n"
        "            }\n"
        "        } else {\n"
        "            content\n"
        "        }\n"
        "        #else\n"
        "        content\n"
        "        #endif\n"
    ),
)

patch(
    "Platform/Shared/VMToolbarModifier.swift",
    anchor=(
        "        #if os(iOS)\n"
        "        if #available(iOS 27, *) {\n"
        "            content.toolbar {\n"
        "                prioritizedToolbarContent\n"
        "            }\n"
        "        } else {\n"
        "            content.toolbar {\n"
        "                groupedToolbarContent\n"
        "            }\n"
        "        }\n"
        "        #else\n"
    ),
    replacement=(
        "        #if os(iOS)\n"
        "        // WINPAD_PATCHED: guard iOS 27 SDK API when building with Xcode 26.6\n"
        "        #if canImport(SwiftUI, _version: 8.0.85)\n"
        "        if #available(iOS 27, *) {\n"
        "            content.toolbar {\n"
        "                prioritizedToolbarContent\n"
        "            }\n"
        "        } else {\n"
        "            content.toolbar {\n"
        "                groupedToolbarContent\n"
        "            }\n"
        "        }\n"
        "        #else\n"
        "        content.toolbar {\n"
        "            groupedToolbarContent\n"
        "        }\n"
        "        #endif\n"
        "        #else\n"
    ),
)

patch(
    "Platform/Shared/VMToolbarModifier.swift",
    anchor=(
        "    #if os(iOS)\n"
        "    /// Separate items so that a bar too short for all of them drops the least important ones first.\n"
        "    ///\n"
        "    /// A vertical bar on the closed iPhone Duo overflows from the bottom, where Run and Stop sit.\n"
        "    @available(iOS 27, *)\n"
        "    @ToolbarContentBuilder\n"
        "    var prioritizedToolbarContent: some ToolbarContent {\n"
    ),
    replacement=(
        "    // WINPAD_PATCHED: guard iOS 27 SDK API when building with Xcode 26.6\n"
        "    #if os(iOS) && canImport(SwiftUI, _version: 8.0.85)\n"
        "    /// Separate items so that a bar too short for all of them drops the least important ones first.\n"
        "    ///\n"
        "    /// A vertical bar on the closed iPhone Duo overflows from the bottom, where Run and Stop sit.\n"
        "    @available(iOS 27, *)\n"
        "    @ToolbarContentBuilder\n"
        "    var prioritizedToolbarContent: some ToolbarContent {\n"
    ),
)

print("WinPad patches applied successfully.")
