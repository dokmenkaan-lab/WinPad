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

print("StikJIT patches applied successfully.")
