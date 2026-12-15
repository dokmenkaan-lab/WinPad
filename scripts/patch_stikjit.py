#!/usr/bin/env python3
"""
Patch StikJIT 2.0.1 source for 64-bit wide JIT addresses and full-width registers.
"""
import pathlib
import sys

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "Vendor/StikJIT-src").resolve()


def replace_exact(rel_path: str, old: str, new: str) -> None:
    p = ROOT / rel_path
    text = p.read_text(encoding="utf-8")
    if new in text:
        print(f"[skip] {rel_path}")
        return
    if old not in text:
        sys.exit(f"[FAIL] {rel_path}: anchor not found:\n{old}")
    p.write_text(text.replace(old, new, 1), encoding="utf-8")
    print(f"[ok]   {rel_path}")


# 1. ScriptRunner.swift: 16 hex digits (64-bit) instead of 9 (36-bit) + error check
replace_exact(
    "Sources/ScriptRunner.swift",
    "    private static let jitPageSize: UInt64 = 16384\n"
    "    private static let jitPageCommandLength = 19",
    "    private static let jitPageSize: UInt64 = 16384\n"
    "    private static let jitPageAddressDigits = 16\n"
    "    private static let jitPageCommandLength = 26",
)

replace_exact(
    "Sources/ScriptRunner.swift",
    "            for _ in 0..<commandsInBatch {\n"
    "                var response: UnsafeMutablePointer<CChar>?\n"
    "                let readError = debug_proxy_read_response(debugProxy, &response)\n"
    "                if let response {\n"
    "                    idevice_string_free(response)\n"
    "                }\n"
    "                if let readError {\n"
    "                    recordExecutionError(IdeviceFFI.consume(readError, fallback: \"debug_proxy_read_response\"))\n"
    "                    return nil\n"
    "                }\n"
    "            }",
    "            for index in 0..<commandsInBatch {\n"
    "                var response: UnsafeMutablePointer<CChar>?\n"
    "                let readError = debug_proxy_read_response(debugProxy, &response)\n"
    "                var answer: String?\n"
    "                if let response {\n"
    "                    answer = String(cString: response)\n"
    "                    idevice_string_free(response)\n"
    "                }\n"
    "                if let readError {\n"
    "                    recordExecutionError(IdeviceFFI.consume(readError, fallback: \"debug_proxy_read_response\"))\n"
    "                    return nil\n"
    "                }\n"
    "                if let answer, answer.hasPrefix(\"E\") {\n"
    "                    let page = batchStart + index\n"
    "                    recordExecutionError(.scriptExecution(\n"
    "                        \"writing JIT page \\(page) at 0x\" +\n"
    "                        String(address + UInt64(page) * Self.jitPageSize, radix: 16) +\n"
    "                        \" was refused: \\(answer)\"))\n"
    "                    return nil\n"
    "                }\n"
    "            }",
)

replace_exact(
    "Sources/ScriptRunner.swift",
    "            buffer[start + 0] = UInt8(ascii: \"$\")\n"
    "            buffer[start + 1] = UInt8(ascii: \"M\")\n"
    "            writeHexAddress(pageAddress, into: &buffer, at: start + 2)\n"
    "            buffer[start + 11] = UInt8(ascii: \",\")\n"
    "            buffer[start + 12] = UInt8(ascii: \"1\")\n"
    "            buffer[start + 13] = UInt8(ascii: \":\")\n"
    "            buffer[start + 14] = UInt8(ascii: \"6\")\n"
    "            buffer[start + 15] = UInt8(ascii: \"9\")\n"
    "            buffer[start + 16] = UInt8(ascii: \"#\")\n"
    "            writeChecksum(into: &buffer, bodyStart: start + 1, hashIndex: start + 16)\n"
    "        }\n\n"
    "        return buffer\n"
    "    }\n\n"
    "    private static func writeHexAddress(_ address: UInt64, into buffer: inout [UInt8], at index: Int) {\n"
    "        for nibble in 0..<9 {\n"
    "            let shift = UInt64((8 - nibble) * 4)\n"
    "            buffer[index + nibble] = hexDigit(UInt8((address >> shift) & 0xf))\n"
    "        }\n"
    "    }",
    "            var cursor = start\n"
    "            buffer[cursor] = UInt8(ascii: \"$\"); cursor += 1\n"
    "            buffer[cursor] = UInt8(ascii: \"M\"); cursor += 1\n"
    "            writeHexAddress(pageAddress, into: &buffer, at: cursor)\n"
    "            cursor += jitPageAddressDigits\n"
    "            buffer[cursor] = UInt8(ascii: \",\"); cursor += 1\n"
    "            buffer[cursor] = UInt8(ascii: \"1\"); cursor += 1\n"
    "            buffer[cursor] = UInt8(ascii: \":\"); cursor += 1\n"
    "            buffer[cursor] = UInt8(ascii: \"6\"); cursor += 1\n"
    "            buffer[cursor] = UInt8(ascii: \"9\"); cursor += 1\n"
    "            buffer[cursor] = UInt8(ascii: \"#\");\n"
    "            writeChecksum(into: &buffer, bodyStart: start + 1, hashIndex: cursor)\n"
    "        }\n\n"
    "        return buffer\n"
    "    }\n\n"
    "    private static func writeHexAddress(_ address: UInt64, into buffer: inout [UInt8], at index: Int) {\n"
    "        for nibble in 0..<jitPageAddressDigits {\n"
    "            let shift = UInt64((jitPageAddressDigits - 1 - nibble) * 4)\n"
    "            buffer[index + nibble] = hexDigit(UInt8((address >> shift) & 0xf))\n"
    "        }\n"
    "    }",
)

# 2. Full 64-bit register parsing in Scripts/legacy.js and Scripts/universal.js
for script_rel in ("Scripts/legacy.js", "Scripts/universal.js"):
    replace_exact(
        script_rel,
        "    let num = 0n;\n"
        "    for (let i = 4; i >= 0; i--) {\n"
        "        num = (num << 8n) | BigInt(bytes[i]);\n"
        "    }",
        "    let num = 0n;\n"
        "    for (let i = bytes.length - 1; i >= 0; i--) {\n"
        "        num = (num << 8n) | BigInt(bytes[i]);\n"
        "    }",
    )
    replace_exact(
        script_rel,
        "    const bytes = [];\n"
        "    for (let i = 0; i < 5; i++) {\n"
        "        bytes.push(Number(num & 0xFFn));\n"
        "        num >>= 8n;\n"
        "    }\n"
        "    while (bytes.length < 8) {\n"
        "        bytes.push(0);\n"
        "    }",
        "    const bytes = [];\n"
        "    for (let i = 0; i < 8; i++) {\n"
        "        bytes.push(Number(num & 0xFFn));\n"
        "        num >>= 8n;\n"
        "    }",
    )

# 3. Fix TXM detection on iOS/iPadOS 26 & 27 (backport StikDebug ef5e962 + .appex sandbox fix)
_stik_root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("Vendor/StikJIT-src")
txm_path = _stik_root / "Sources" / "ProcessInfo+TXM.swift"
if txm_path.exists():
    txm_text = txm_path.read_text(encoding="utf-8")
    if "import Darwin" not in txm_text:
        txm_text = "import Darwin\n" + txm_text
    if "winpad_ios27_txm_patch" not in txm_text:
        target_guard = "guard memoryMap != 0 else { return .unknown }"
        if target_guard not in txm_text:
            raise SystemExit(f"Expected '{target_guard}' in {txm_path}")
        txm_hardware_patch = """// winpad_ios27_txm_patch: IODeviceTree:/chosen/memory-map breaks on iOS 26/27 and inside .appex sandboxes
        if let hardwareTXM = Self.winpadKnownHardwareTXMStatus() {
            return hardwareTXM
        }
        guard memoryMap != 0 else { return .unknown }"""
        txm_text = txm_text.replace(target_guard, txm_hardware_patch, 1)

        # Inject fileprivate helper in a same-file ProcessInfo extension (safe regardless of enum placement)
        helper_method = """
extension ProcessInfo {
    fileprivate static func winpadKnownHardwareTXMStatus() -> TXMStatus? {
        #if targetEnvironment(simulator)
        return .absent
        #else
        var systemInfo = utsname()
        uname(&systemInfo)
        let hardware = withUnsafePointer(to: &systemInfo.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                String(cString: $0)
            }
        }
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        if osVersion.majorVersion >= 27 {
            if hardware == "iPad8,11" || hardware == "iPad8,12" {
                return .absent
            }
            if hardware.hasPrefix("iPad") || hardware.hasPrefix("iPhone") {
                return .present
            }
        } else if osVersion.majorVersion == 26 {
            func parsePair(_ prefix: String) -> (Int, Int)? {
                guard hardware.hasPrefix(prefix) else { return nil }
                let rest = hardware.dropFirst(prefix.count)
                let parts = rest.split(separator: ",")
                guard parts.count == 2,
                      let major = Int(parts[0]),
                      let minor = Int(parts[1]) else {
                    return nil
                }
                return (major, minor)
            }
            if let pair = parsePair("iPad"), pair >= (14, 5) {
                return .present
            }
            if let pair = parsePair("iPhone"), pair >= (14, 2) {
                return .present
            }
        }
        return nil
        #endif
    }
}
"""
        import re as _re
        if "enum TXMStatus" not in txm_text and "-> TXMStatus" not in txm_text:
            m = _re.search(r"(?:->|:)\s*([A-Za-z0-9_.]+)\s*\{[^}]*return\s+\.unknown", txm_text, _re.DOTALL)
            if m:
                inferred_type = m.group(1).strip().rstrip("?")
                helper_method = helper_method.replace("-> TXMStatus?", f"-> {inferred_type}?")
        txm_text = txm_text.rstrip() + "\n" + helper_method
    txm_path.write_text(txm_text, encoding="utf-8")
    print("Patched ProcessInfo+TXM.swift for iOS/iPadOS 26 & 27 TXM detection.")
else:
    print(f"Warning: {txm_path} not found.")

print("StikJIT patches applied successfully.")
