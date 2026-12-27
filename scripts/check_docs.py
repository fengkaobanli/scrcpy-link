#!/usr/bin/env python3
"""
Read-only engineering documentation, localization, protocol-constant, and
public-repo redaction checker for `scrcpy-link`.

Zero third-party dependencies (Python 3 standard library only, macOS/Windows/Linux).
Exit code 0 when all 6 checks pass, non-zero otherwise.
"""

from __future__ import annotations

import os
import re
import sys
from pathlib import Path
from typing import Dict, List, Set, Tuple

REPO_ROOT = Path(__file__).resolve().parent.parent

OWN_DOCS: List[Path] = [
    REPO_ROOT / "AGENTS.md",
    REPO_ROOT / "CLAUDE.md",
    REPO_ROOT / "CONTRIBUTING.md",
    REPO_ROOT / "README.md",
    REPO_ROOT / "README_en.md",
    REPO_ROOT / "android-cam" / "README.md",
    REPO_ROOT / "scrcpy-app" / "LatencyTest" / "README.md",
]

# Dynamic discovery for docs/*.md and docs/archive/*.md
def collect_own_docs() -> List[Path]:
    seen: Set[Path] = set()
    docs: List[Path] = []
    candidates = list(OWN_DOCS)
    docs_dir = REPO_ROOT / "docs"
    if docs_dir.is_dir():
        candidates.extend(sorted(docs_dir.glob("*.md")))
        archive_dir = docs_dir / "archive"
        if archive_dir.is_dir():
            candidates.extend(sorted(archive_dir.glob("*.md")))
    for p in candidates:
        rp = p.resolve()
        if rp not in seen and rp.is_file():
            seen.add(rp)
            docs.append(rp)
    return docs


def rel(path: Path) -> str:
    return path.resolve().relative_to(REPO_ROOT).as_posix()


def strip_fenced_code_blocks(text: str) -> str:
    return re.sub(r"```.*?```", "", text, flags=re.DOTALL)


# ---------------------------------------------------------------------------
# Check 1: AGENTS.md conciseness (<= 180 lines)
# ---------------------------------------------------------------------------
def check_agents_length() -> Tuple[bool, str]:
    agents = REPO_ROOT / "AGENTS.md"
    if not agents.is_file():
        return False, "AGENTS.md does not exist"
    lines = agents.read_text(encoding="utf-8").splitlines()
    count = len(lines)
    if count > 180:
        return False, f"AGENTS.md has {count} lines (limit: <= 180)"
    return True, f"AGENTS.md has {count}/180 lines"


# ---------------------------------------------------------------------------
# Check 2: Relative Markdown links in all repo-owned docs
# ---------------------------------------------------------------------------
LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)]+)\)")


def check_markdown_links(docs: List[Path]) -> Tuple[bool, str]:
    broken: List[str] = []
    checked = 0
    for doc in docs:
        content = strip_fenced_code_blocks(doc.read_text(encoding="utf-8"))
        for match in LINK_RE.finditer(content):
            raw_target = match.group(1).strip()
            if not raw_target:
                continue
            # Strip optional title: path "title"
            target = raw_target.split()[0].strip("<>")
            if re.match(r"^(https?://|mailto:|tel:|#)", target, flags=re.IGNORECASE):
                continue
            path_part = target.split("#", 1)[0].split("?", 1)[0]
            if not path_part:
                continue
            resolved = (doc.parent / path_part).resolve()
            checked += 1
            if not resolved.exists():
                broken.append(f"{rel(doc)} -> {target}")
    if broken:
        return False, f"{len(broken)} broken relative link(s): " + "; ".join(broken)
    return True, f"Verified {checked} relative links across {len(docs)} docs"


# ---------------------------------------------------------------------------
# Check 3: iOS Localizable.strings UTF-16 BE (with BOM FE FF) & 0-diff keys
# ---------------------------------------------------------------------------
STRINGS_ENTRY_RE = re.compile(r'^\s*"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;', re.MULTILINE)


def parse_utf16be_strings(path: Path) -> Tuple[bool, Set[str], str]:
    if not path.is_file():
        return False, set(), f"Missing file: {rel(path)}"
    raw = path.read_bytes()
    if not raw.startswith(b"\xfe\xff"):
        return False, set(), f"{rel(path)} does not start with UTF-16 BE BOM (FE FF)"
    try:
        text = raw[2:].decode("utf-16-be")
    except UnicodeDecodeError as exc:
        return False, set(), f"{rel(path)} failed UTF-16 BE decode: {exc}"
    # Remove block comments /* ... */ and line comments // ...
    no_block = re.sub(r"/\*.*?\*/", "", text, flags=re.DOTALL)
    keys: Set[str] = set()
    for line in no_block.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("//"):
            continue
        m = STRINGS_ENTRY_RE.match(stripped)
        if m:
            keys.add(m.group(1))
    if not keys:
        return False, set(), f"{rel(path)} parsed 0 localization keys"
    return True, keys, f"{len(keys)} keys"


def check_ios_localizable_strings() -> Tuple[bool, str]:
    en_path = REPO_ROOT / "scrcpy-app" / "Scrcpy Remote" / "en.lproj" / "Localizable.strings"
    zh_path = REPO_ROOT / "scrcpy-app" / "Scrcpy Remote" / "zh-Hans.lproj" / "Localizable.strings"

    ok_en, en_keys, msg_en = parse_utf16be_strings(en_path)
    if not ok_en:
        return False, msg_en
    ok_zh, zh_keys, msg_zh = parse_utf16be_strings(zh_path)
    if not ok_zh:
        return False, msg_zh

    only_en = sorted(en_keys - zh_keys)
    only_zh = sorted(zh_keys - en_keys)
    if only_en or only_zh:
        parts = []
        if only_en:
            parts.append(f"only in en ({len(only_en)}): {only_en[:5]}")
        if only_zh:
            parts.append(f"only in zh-Hans ({len(only_zh)}): {only_zh[:5]}")
        return False, "Localizable.strings key mismatch: " + "; ".join(parts)

    return True, f"en & zh-Hans Localizable.strings are UTF-16 BE (FE FF BOM) with {len(en_keys)} identical keys (0 diff)"


# ---------------------------------------------------------------------------
# Check 4: Protocol & build/CI constant consistency across code and docs
# ---------------------------------------------------------------------------
def read_utf8(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def check_protocol_and_config_constants() -> Tuple[bool, str]:
    errors: List[str] = []

    ios_cam = read_utf8(REPO_ROOT / "scrcpy-app" / "Scrcpy Remote" / "RemoteCameraProtocol.swift")
    android_scam = read_utf8(REPO_ROOT / "android-cam" / "app" / "src" / "main" / "java" / "com" / "fengkaobanli" / "scrcpycam" / "stream" / "ScamProtocol.kt")
    android_haptic = read_utf8(REPO_ROOT / "android-cam" / "app" / "src" / "main" / "java" / "com" / "fengkaobanli" / "scrcpycam" / "stream" / "ScmcHapticProtocol.kt")
    android_companion = read_utf8(REPO_ROOT / "android-cam" / "app" / "src" / "main" / "java" / "com" / "scrcpy" / "remote" / "companion" / "CompanionService.java")
    ios_companion = read_utf8(REPO_ROOT / "scrcpy-app" / "Scrcpy Remote" / "AndroidCompanionBridge.swift")
    android_gradle = read_utf8(REPO_ROOT / "android-cam" / "app" / "build.gradle.kts")
    ios_ci = read_utf8(REPO_ROOT / ".github" / "workflows" / "build-ios-ipa.yml")

    doc_cam = read_utf8(REPO_ROOT / "docs" / "remote-camera-protocol.md")
    doc_comp = read_utf8(REPO_ROOT / "docs" / "companion-protocol.md")
    doc_android = read_utf8(REPO_ROOT / "docs" / "android-guide.md")
    doc_agents = read_utf8(REPO_ROOT / "AGENTS.md")

    # 4.1 MAX_PAYLOAD_LEN = 16_777_216 (16 MiB), and no 8_388_608 drift in doc
    if "maxPayloadLength: UInt32 = 16_777_216" not in ios_cam:
        errors.append("RemoteCameraProtocol.swift missing maxPayloadLength = 16_777_216")
    if "MAX_PAYLOAD_LEN = 16 * 1024 * 1024" not in android_scam:
        errors.append("ScamProtocol.kt missing MAX_PAYLOAD_LEN = 16 * 1024 * 1024")
    if "16_777_216" not in doc_cam:
        errors.append("docs/remote-camera-protocol.md missing 16_777_216 payload cap")
    if "8_388_608" in doc_cam:
        errors.append("docs/remote-camera-protocol.md still contains stale 8_388_608 cap")

    # 4.2 EVT_HAPTIC (0x11)
    if "case haptic = 0x11" not in ios_cam:
        errors.append("RemoteCameraProtocol.swift missing case haptic = 0x11")
    if "EVT_HAPTIC: Int = 0x11" not in android_haptic:
        errors.append("ScmcHapticProtocol.kt missing EVT_HAPTIC = 0x11")
    if "EVT_HAPTIC" not in doc_cam or "0x11" not in doc_cam:
        errors.append("docs/remote-camera-protocol.md missing EVT_HAPTIC (0x11)")

    # 4.3 Companion PROTOCOL_VERSION = 3 and localabstract:scrcpy_companion
    if "PROTOCOL_VERSION = 3" not in android_companion or 'SOCKET_NAME = "scrcpy_companion"' not in android_companion:
        errors.append("CompanionService.java missing PROTOCOL_VERSION = 3 or SOCKET_NAME = scrcpy_companion")
    if 'socketName = "scrcpy_companion"' not in ios_companion or "expectedProtocolVersion = 3" not in ios_companion:
        errors.append("AndroidCompanionBridge.swift missing scrcpy_companion / expectedProtocolVersion = 3")
    if "PROTOCOL_VERSION = 3" not in doc_comp or "localabstract:scrcpy_companion" not in doc_comp:
        errors.append("docs/companion-protocol.md missing PROTOCOL_VERSION = 3 or localabstract:scrcpy_companion")

    # 4.4 Android applicationId vs namespace split
    if 'applicationId = "com.fengkaobanli.scrcpylink"' not in android_gradle:
        errors.append("android-cam/app/build.gradle.kts missing applicationId com.fengkaobanli.scrcpylink")
    if 'namespace = "com.fengkaobanli.scrcpycam"' not in android_gradle:
        errors.append("android-cam/app/build.gradle.kts missing namespace com.fengkaobanli.scrcpycam")
    for name, text in [("docs/android-guide.md", doc_android), ("AGENTS.md", doc_agents)]:
        if "com.fengkaobanli.scrcpylink" not in text or "com.fengkaobanli.scrcpycam" not in text:
            errors.append(f"{name} missing applicationId/namespace alignment")

    # 4.5 iOS CI Bundle ID & Display Name assertions
    if 'com.mobile.scrcpy-ios.remotecam' not in ios_ci or 'Scrcpy Remote Cam' not in ios_ci:
        errors.append("build-ios-ipa.yml missing expected Bundle ID / Display Name assertions")
    if 'com.mobile.scrcpy-ios.remotecam' not in doc_agents or 'Scrcpy Remote Cam' not in doc_agents:
        errors.append("AGENTS.md missing iOS CI Bundle ID / Display Name assertions")

    if errors:
        return False, "; ".join(errors)
    return True, "All protocol (SCAM/SCMC/EVT_HAPTIC/Companion v3) & build/CI constants match source"


# ---------------------------------------------------------------------------
# Check 5: Public-repo redaction & zero legacy personal repo references
# ---------------------------------------------------------------------------
# Build path tokens dynamically so this script never triggers false positives if scanned.
MAC_ABS_RE = re.compile(r"/" + r"Users/[A-Za-z0-9._-]+")
WIN_ABS_RE = re.compile(r"[A-Za-z]:[/\\]" + r"Users[/\\][A-Za-z0-9._-]+")
LEGACY_PERSONAL_REPO_RE = re.compile(r"fengkaobanli/" + r"scrcpy-mobile", flags=re.IGNORECASE)
# Standard Apple CoreDevice UUID (8-4-4-4-12 hex) or 40-char/24-char iOS UDID patterns
COREDEVICE_UUID_RE = re.compile(r"\b[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\b")
IOS_MODERN_UDID_RE = re.compile(r"\b0000[0-9A-F]{4}-[0-9A-F]{16}\b", flags=re.IGNORECASE)
# Explicit personal Apple Team ID assignment (exclude placeholder <...>)
TEAM_ID_ASSIGN_RE = re.compile(
    r"(?:DEVELOPMENT_TEAM|TEAM_ID|teamID)\s*[:=]\s*['\"]?([A-Z0-9]{10})['\"]?"
)
# Private LAN / Tailscale literal IPv4 (exclude doc placeholders 192.168.1.100 in LatencyTest & 100.x.y.z)
TAILSCALE_IP_RE = re.compile(r"\b100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}\b")
PRIVATE_LAN_IP_RE = re.compile(r"\b(?:192\.168|10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}\b")


def check_redaction(docs: List[Path]) -> Tuple[bool, str]:
    findings: List[str] = []
    for doc in docs:
        rpath = rel(doc)
        text = doc.read_text(encoding="utf-8")

        if LEGACY_PERSONAL_REPO_RE.search(text):
            findings.append(f"{rpath}: legacy personal repo URL reference")
        if MAC_ABS_RE.search(text) or WIN_ABS_RE.search(text):
            findings.append(f"{rpath}: host absolute user path found")
        if COREDEVICE_UUID_RE.search(text) or IOS_MODERN_UDID_RE.search(text):
            findings.append(f"{rpath}: potential device UUID/UDID found")
        if TEAM_ID_ASSIGN_RE.search(text):
            findings.append(f"{rpath}: literal Apple Team ID assignment found")
        if TAILSCALE_IP_RE.search(text):
            findings.append(f"{rpath}: literal Tailscale CGNAT IP found")
        # LatencyTest/README.md is an upstream example doc containing RFC1918 example 192.168.1.100
        if rpath != "scrcpy-app/LatencyTest/README.md" and PRIVATE_LAN_IP_RE.search(text):
            findings.append(f"{rpath}: literal private LAN IP found")

    if findings:
        return False, "; ".join(findings)
    return True, f"Zero redaction violations or legacy personal repo links across {len(docs)} docs"


# ---------------------------------------------------------------------------
# Check 6: .gitignore sensitive-file protection
# ---------------------------------------------------------------------------
REQUIRED_GITIGNORE_ENTRIES = [
    "resign/",
    "*.keystore",
    "AGENTS.local.md",
    "CLAUDE.local.md",
]


def check_gitignore() -> Tuple[bool, str]:
    gi = REPO_ROOT / ".gitignore"
    if not gi.is_file():
        return False, ".gitignore not found"
    lines = {line.strip() for line in gi.read_text(encoding="utf-8").splitlines() if line.strip() and not line.strip().startswith("#")}
    missing = [item for item in REQUIRED_GITIGNORE_ENTRIES if item not in lines]
    if missing:
        return False, f".gitignore missing required entries: {', '.join(missing)}"
    return True, f".gitignore covers all required sensitive entries ({', '.join(REQUIRED_GITIGNORE_ENTRIES)})"


def main() -> int:
    docs = collect_own_docs()
    checks = [
        ("1. AGENTS.md conciseness (<= 180 lines)", lambda: check_agents_length()),
        ("2. Internal relative Markdown links", lambda: check_markdown_links(docs)),
        ("3. iOS Localizable.strings UTF-16 BE & key parity", lambda: check_ios_localizable_strings()),
        ("4. Protocol & build/CI constant consistency", lambda: check_protocol_and_config_constants()),
        ("5. Public-repo redaction & legacy-repo scan", lambda: check_redaction(docs)),
        ("6. .gitignore sensitive-file protection", lambda: check_gitignore()),
    ]

    all_ok = True
    print(f"=== scrcpy-link docs & engineering checks ({REPO_ROOT.name}) ===")
    for title, fn in checks:
        ok, detail = fn()
        status = "PASS" if ok else "FAIL"
        print(f"[{status}] {title}: {detail}")
        if not ok:
            all_ok = False

    if all_ok:
        print("All 6 checks passed.")
        return 0
    print("One or more checks failed.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
