#!/usr/bin/env python3
"""Keep the internal GhosttyKit ABI out of native UI and feature code."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "macos/Sources"
# Each native owner keeps its legacy C adapters together during the port.
adapters = {SOURCES / owner / "Bridge" for owner in ("App", "Session", "TerminalCore", "Renderer")}
paths = [path for path in SOURCES.rglob("*.swift")
         if path.parent not in adapters]

errors = []
for path in sorted(paths):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        code = line.split("//", 1)[0]
        if re.search(r"\bimport GhosttyKit\b|\bghostty_[a-z_]+\b|\bunsafeCValue\b|\bwithCValue\b", code):
            errors.append(f"{path.relative_to(ROOT)}:{number}: C ABI belongs in the Ghostty bridge")
        if re.search(r'perform\(action:\s*"', code):
            errors.append(f"{path.relative_to(ROOT)}:{number}: fixed actions need a typed bridge command")

# Configuration values are decoded once; consumers and the observable facade
# cannot grow a second path that queries mutable core values on every read.
for path in sorted(path for adapter in adapters for path in adapter.glob("*.swift")):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        code = line.split("//", 1)[0]
        if re.search(r"\bghostty_config_view(?:_s|\s*\()", code) and path not in {
                SOURCES / "App/Bridge/Ghostty.ConfigurationDisplay.swift",  # writes the immutable projection
                SOURCES / "App/Bridge/Ghostty.ConfigSnapshot.swift",       # decodes UI values
        }:
            errors.append(f"{path.relative_to(ROOT)}:{number}: config values belong in snapshot decoding")
        if re.search(r"\bghostty_config_(?:new|clone|free|load_\w+|finalize)\s*\(", code) and path.name != "Ghostty.ConfigHandle.swift":
            errors.append(f"{path.relative_to(ROOT)}:{number}: ConfigHandle owns the core configuration")

# Swift also uses this order for terminal protocol lookups outside the AppKit bridge.
key_source = (SOURCES / "TerminalCore/PhysicalKey.swift").read_text()
key_block = key_source.split("let protocolKeys: [Self] = [", 1)[1].split("]", 1)[0]
native_keys = [key.lower() for key in re.findall(r"\.(\w+)", key_block)]
header = (ROOT / "include/ghostty.h").read_text()
key_enum = header.split("GHOSTTY_KEY_UNIDENTIFIED,", 1)[1].split("} ghostty_input_key_e;", 1)[0]
c_keys = [key.replace("_", "").lower() for key in re.findall(r"^\s*GHOSTTY_KEY_(\w+),", key_enum, re.M)]
declared_keys = re.findall(r"^    case (\w+)$", key_source.split("let protocolKeys:", 1)[0], re.M)
if native_keys != c_keys or set(native_keys) != {key.lower() for key in declared_keys}:
    errors.append("PhysicalKey protocol IDs must match the internal C key enum")

if errors:
    raise SystemExit("\n".join(errors))
print(f"PASS: {len(paths)} native UI/feature files use the typed bridge")
