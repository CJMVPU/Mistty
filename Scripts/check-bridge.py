#!/usr/bin/env python3
"""Keep terminal values in Swift and system imports at the platform boundary."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "Sources"
# Platform APIs and raw handles belong to the owning adapters.
adapters = {SOURCES / owner / "Bridge" for owner in ("App", "Session", "TerminalCore", "Renderer")}
paths = [path for path in SOURCES.rglob("*.swift")
         if path.parent not in adapters]

errors = []
for path in sorted(paths):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        code = line.split("//", 1)[0]
        if re.search(r"\bimport (?:MisttyGPU|MisttyRegex|PlatformSupport)\b|\bghostty_[a-z_]+\b|\bunsafeCValue\b|\bwithCValue\b", code):
            errors.append(f"{path.relative_to(ROOT)}:{number}: platform handles belong in the owning adapter")
        if re.search(r'perform\(action:\s*"', code):
            errors.append(f"{path.relative_to(ROOT)}:{number}: fixed actions need a typed bridge command")

# Configuration values are decoded once; consumers and the observable facade
# cannot grow a second path that queries mutable core values on every read.
for path in sorted(path for adapter in adapters for path in adapter.glob("*.swift")):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        code = line.split("//", 1)[0]
        if re.search(r"\bConfigView\b", code) and path.name not in {"ConfigurationDisplay.swift", "ConfigSnapshot.swift"}:
            errors.append(f"{path.relative_to(ROOT)}:{number}: config values belong in snapshot decoding")

# pthread_create carries one context pointer. CFArray returns untyped elements.
# Keep Swift-to-Swift calls typed, including calls within the adapters themselves.
opaque_boundaries = {
    "Renderer/TerminalRenderWorker.swift": ("Unmanaged.passUnretained(self).toOpaque()", "Unmanaged<TerminalRenderWorker>.fromOpaque(context)"),
    "Renderer/CoreTextFontRegistry.swift": ("Unmanaged<CTFontDescriptor>.fromOpaque(CFArrayGetValueAtIndex(",),
    "Renderer/CoreTextShaper.swift": ("Unmanaged<CTRun>.fromOpaque(CFArrayGetValueAtIndex(",),
}
for path in SOURCES.rglob("*.swift"):
    source = path.read_text()
    if re.search(r"\bghostty_\w+_(?:s|u|e|t|fn)\b", source):
        errors.append(f"{path.relative_to(ROOT)}: use native Swift types")
    code = re.sub(r"//[^\n]*", "", source)
    if path.parent == SOURCES / "App/Bridge" and re.search(r"\bUnmanaged\b", code):
        errors.append(f"{path.relative_to(ROOT)}: keep Swift app and configuration references under ARC")
    if path.relative_to(SOURCES).parts[0] in {"Session", "Renderer", "TerminalCore"} and re.search(r"\bOptionGeneration\b", code):
        errors.append(f"{path.relative_to(ROOT)}: pass a projection instead of the app configuration generation")
    # The option store and its app projections have no unmanaged backing
    # block. Byte buffers used during a synchronous parse remain permitted.
    if path.parent == SOURCES / "App/Bridge" and path.name in {
        "NativeOptions.swift", "ConfigurationLoad.swift", "ConfigurationDisplay.swift",
        "ConfigurationSession.swift", "ConfigurationDiagnostics.swift", "ConfigurationNames.swift",
        "ConfigurationCommand.swift", "ConfigurationKeyRemaps.swift", "SettingsValues.swift",
    } and re.search(r"\b(?:Unsafe(?:Mutable)?RawPointer|malloc|calloc|realloc|posix_memalign|free|assumingMemoryBound)\b", code):
        errors.append(f"{path.relative_to(ROOT)}: use Swift-owned option values and typed projections")
    if path.relative_to(SOURCES).parts[0] == "TerminalCore" and re.search(
        r"\b(?:HistoryNodeLayout|ScreenPageLinks|mapping_offset|residency_offset|ownership_offset)\b"
        r"|MemoryLayout<HistoryNodeRecord>\.offset\s*\(", code
    ):
        errors.append(f"{path.relative_to(ROOT)}: access typed history node fields directly")
    for allowed in opaque_boundaries.get(path.relative_to(SOURCES).as_posix(), ()):
        code = code.replace(allowed, "", 1)
    if re.search(r"\.\s*(?:toOpaque|fromOpaque)\s*\(|@convention\s*\(\s*c\s*\)", code):
        errors.append(f"{path.relative_to(ROOT)}: pass typed references and closures between Swift owners")
for path in (ROOT / "include").glob("*.h"):
    if path.name not in {"MisttyGPU.h", "MisttyRegex.h", "PlatformSupport.h"}:
        errors.append(f"{path.name}: keep business data in Swift")

# Swift also uses this order for terminal protocol lookups outside the AppKit adapter.
key_source = (SOURCES / "TerminalCore/PhysicalKey.swift").read_text()
key_block = key_source.split("let protocolKeys: [Self] = [", 1)[1].split("]", 1)[0]
native_keys = [key.lower() for key in re.findall(r"\.(\w+)", key_block)]
values = (SOURCES / "TerminalCore/Values/InputValues.swift").read_text()
block = values.split("struct PhysicalKeyCode:", 1)[1].split("\n}", 1)[0]
codes = [(key.lower(), int(number)) for key, number in re.findall(r"static let (\w+) = Self\((\d+)\)", block)]
declared_keys = re.findall(r"^    case (\w+)$", key_source.split("let protocolKeys:", 1)[0], re.M)
if codes != list(zip(["unidentified", *native_keys], range(len(native_keys) + 1))) or set(native_keys) != {key.lower() for key in declared_keys}:
    errors.append("PhysicalKey protocol IDs must match the session key codes")

if errors:
    raise SystemExit("\n".join(errors))
print(f"PASS: {len(paths)} native UI/feature files use the typed bridge")
