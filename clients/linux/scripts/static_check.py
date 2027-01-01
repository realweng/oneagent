#!/usr/bin/env python3
"""Static validation for the OneAgent Linux Qt 6 client (no Linux Qt toolchain needed).

Checks:
  - required source/QML/translation/packaging files exist
  - TS files parse as valid XML, have matching contexts/messages, no empty translations,
    and cover every qsTr()/tr() literal in QML and C++ sources
  - desktop entry parses as INI/XML-safe key=value metadata
  - QML files have balanced delimiters and do not use WebView / QtWebEngine / TCP sockets
  - C++ files use Q_SIGNALS/Q_SLOTS/Q_EMIT (QT_NO_KEYWORDS) and no TCP listener sockets
  - CMake wires Qt QuickWidgets/QML, dynamic Qt (no static Qt), QML resources,
    translations, desktop file, icon, and NOTICE installation
  - build_appimage.sh and embedded AppRun pass `bash -n`
"""
from __future__ import annotations

import configparser
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

LINUX_DIR = Path(__file__).resolve().parent.parent
ROOT = LINUX_DIR.parent.parent
FAILURES: list[str] = []
NOTES: list[str] = []


def fail(message: str) -> None:
    FAILURES.append(message)


def note(message: str) -> None:
    NOTES.append(message)


def check(condition: bool, message: str) -> None:
    if not condition:
        fail(message)


# --- Required files -----------------------------------------------------------------------
REQUIRED = [
    "CMakeLists.txt",
    "NOTICE.md",
    "README.md",
    "packaging/oneagent.desktop",
    "licenses/LGPL-3.0-notice.txt",
    "licenses/QTermWidget-GPL-2.0-notice.txt",
    "scripts/build_appimage.sh",
    "translations/oneagent_en_US.ts",
    "translations/oneagent_zh_CN.ts",
    "src/main.cpp",
    "src/AppController.cpp",
    "src/AppController.h",
    "src/DaemonLauncher.cpp",
    "src/DaemonLauncher.h",
    "src/Diagnostics.cpp",
    "src/Diagnostics.h",
    "src/MainWindow.cpp",
    "src/MainWindow.h",
    "src/TerminalPanel.cpp",
    "src/TerminalPanel.h",
    "src/ThemeTokens.cpp",
    "src/ThemeTokens.h",
    "src/UdsIpcClient.cpp",
    "src/UdsIpcClient.h",
    "qml/Main.qml",
    "qml/Sidebar.qml",
    "qml/Conversation.qml",
    "qml/ApprovalCard.qml",
    "qml/Composer.qml",
    "qml/Inspector.qml",
    "qml/SettingsSheet.qml",
    "qml/ActionButton.qml",
]
for rel in REQUIRED:
    check((LINUX_DIR / rel).is_file(), f"missing required file: {rel}")

# --- Source string extraction -------------------------------------------------------------
QS_TR = re.compile(r'qsTr\("((?:[^"\\]|\\.)*)"\)')
C_TR = re.compile(r'(?<![A-Za-z_])tr\("((?:[^"\\]|\\.)*)"\)')

collected: dict[str, list[str]] = {}
for path in sorted((LINUX_DIR / "qml").glob("*.qml")):
    found = QS_TR.findall(path.read_text(encoding="utf-8"))
    if found:
        collected[path.stem] = found
for path in sorted((LINUX_DIR / "src").glob("*.cpp")):
    found = C_TR.findall(path.read_text(encoding="utf-8"))
    if found:
        collected[path.stem] = found


# --- TS validation ------------------------------------------------------------------------
def parse_ts(path: Path) -> dict[str, dict[str, str]]:
    try:
        tree = ET.parse(path)
    except ET.ParseError as exc:
        fail(f"{path.name}: invalid XML: {exc}")
        return {}
    root = tree.getroot()
    check(root.tag == "TS", f"{path.name}: root tag is {root.tag}")
    result: dict[str, dict[str, str]] = {}
    for ctx in root.findall("context"):
        name_el = ctx.find("name")
        if name_el is None or not (name_el.text or "").strip():
            fail(f"{path.name}: context missing <name>")
            continue
        name = name_el.text.strip()
        messages: dict[str, str] = {}
        for msg in ctx.findall("message"):
            src_el = msg.find("source")
            tr_el = msg.find("translation")
            if src_el is None or tr_el is None:
                fail(f"{path.name}: context {name}: malformed <message>")
                continue
            src = src_el.text or ""
            tr = tr_el.text or ""
            if not tr.strip():
                fail(f"{path.name}: context {name}: empty translation for {src!r}")
            if tr_el.attrib.get("type") == "unfinished":
                fail(f"{path.name}: context {name}: unfinished translation for {src!r}")
            if src in messages:
                fail(f"{path.name}: context {name}: duplicate source {src!r}")
            messages[src] = tr
        result[name] = messages
    return result


ts_en = parse_ts(LINUX_DIR / "translations/oneagent_en_US.ts")
ts_zh = parse_ts(LINUX_DIR / "translations/oneagent_zh_CN.ts")

check(set(ts_en) == set(ts_zh), f"TS context mismatch: en={sorted(set(ts_en) - set(ts_zh))} zh={sorted(set(ts_zh) - set(ts_en))}")
check(set(collected) == set(ts_en), f"TS contexts != source contexts: only_source={sorted(set(collected) - set(ts_en))} only_ts={sorted(set(ts_en) - set(collected))}")
for ctx, strings in sorted(collected.items()):
    uniq = set(strings)
    en_msgs = set(ts_en.get(ctx, {}))
    zh_msgs = set(ts_zh.get(ctx, {}))
    missing_en = sorted(uniq - en_msgs)
    missing_zh = sorted(uniq - zh_msgs)
    if missing_en:
        fail(f"en_US missing {ctx}: {missing_en}")
    if missing_zh:
        fail(f"zh_CN missing {ctx}: {missing_zh}")
    extra_en = sorted(en_msgs - uniq)
    if extra_en:
        fail(f"en_US has stale {ctx}: {extra_en}")
check(len(ts_en) > 0, "no TS contexts found")
for ctx in ts_en:
    check(set(ts_en[ctx]) == set(ts_zh.get(ctx, {})), f"message sets differ for context {ctx}")
    for src, tr in ts_en[ctx].items():
        if tr != src:
            fail(f"en_US translation differs from source in {ctx}: {src!r} -> {tr!r}")
note(f"translations: {len(ts_en)} contexts, {sum(len(v) for v in ts_en.values())} messages (en_US/zh_CN parity OK)")

# --- Desktop entry ------------------------------------------------------------------------
desktop_path = LINUX_DIR / "packaging/oneagent.desktop"
try:
    parser = configparser.ConfigParser(interpolation=None)
    parser.read(desktop_path, encoding="utf-8")
    check(parser.has_section("Desktop Entry"), "desktop entry missing [Desktop Entry]")
    if parser.has_section("Desktop Entry"):
        entry = parser["Desktop Entry"]
        for key in ("Type", "Name", "Exec", "Icon", "Categories"):
            check(bool(entry.get(key, "").strip()), f"desktop entry missing {key}")
        check(entry.get("Exec", "").strip() == "oneagent-linux", "desktop Exec must be oneagent-linux")
        check(entry.get("Icon", "").strip() == "oneagent", "desktop Icon must match installed oneagent.png")
        check(entry.get("Name[zh_CN]", "").strip() != "", "desktop entry missing Name[zh_CN]")
        check(entry.get("Comment[zh_CN]", "").strip() != "", "desktop entry missing Comment[zh_CN]")
except configparser.Error as exc:
    fail(f"desktop entry parse error: {exc}")

# --- QML static validation ----------------------------------------------------------------
FORBIDDEN_QML = re.compile(r"\b(WebView|WebEngineView|QtWebEngine|QTcpServer|QTcpSocket)\b")


def strip_strings_and_comments(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and nxt == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        if ch in ('"', "'", "`"):
            quote = ch
            i += 1
            while i < n:
                if text[i] == "\\":
                    i += 2
                    continue
                if text[i] == quote:
                    i += 1
                    break
                i += 1
            out.append('""')
            continue
        out.append(ch)
        i += 1
    return "".join(out)


pairs = {"{": "}", "(": ")", "[": "]"}
closing = {v: k for k, v in pairs.items()}
for qml_path in sorted((LINUX_DIR / "qml").glob("*.qml")):
    raw = qml_path.read_text(encoding="utf-8")
    check("import QtQuick" in raw, f"{qml_path.name}: missing import QtQuick")
    if FORBIDDEN_QML.search(raw):
        fail(f"{qml_path.name}: forbidden WebView/TCP API referenced")
    code = strip_strings_and_comments(raw)
    stack: list[str] = []
    balanced = True
    for ch in code:
        if ch in pairs:
            stack.append(ch)
        elif ch in closing:
            if not stack or stack[-1] != closing[ch]:
                balanced = False
                break
            stack.pop()
    if not balanced or stack:
        fail(f"{qml_path.name}: unbalanced delimiters (unclosed={stack[:5]})")
    if "qsTr(" not in raw and qml_path.name not in ("ActionButton.qml",):
        note(f"{qml_path.name}: no qsTr calls (component may be purely structural)")

# --- C++ static validation ----------------------------------------------------------------
FORBIDDEN_CPP = re.compile(r"\b(QTcpServer|QTcpSocket|QWebEngineView|QQmlWebChannel)\b")
for cpp_path in sorted((LINUX_DIR / "src").glob("*.*")):
    raw = cpp_path.read_text(encoding="utf-8")
    if FORBIDDEN_CPP.search(raw):
        fail(f"{cpp_path.name}: forbidden WebView/TCP API referenced")
    if cpp_path.suffix == ".h":
        check("Q_OBJECT" in raw or cpp_path.name in (), f"{cpp_path.name}: missing Q_OBJECT")
        check(re.search(r"(?m)^\s*signals\s*:", raw) is None, f"{cpp_path.name}: use Q_SIGNALS (QT_NO_KEYWORDS)")
        check(re.search(r"(?m)^\s*slots\s*:", raw) is None, f"{cpp_path.name}: use Q_SLOTS (QT_NO_KEYWORDS)")
    if cpp_path.suffix == ".cpp":
        check(re.search(r"(?m)^\s*emit\s+[A-Za-z_]", raw) is None, f"{cpp_path.name}: use Q_EMIT (QT_NO_KEYWORDS)")
        check(re.search(r"(?m)^\s*signals\s*:", raw) is None, f"{cpp_path.name}: use Q_SIGNALS (QT_NO_KEYWORDS)")

# C++ delimiter balance (ignores strings/comments) for syntax sanity without Qt headers.
def strip_cpp_strings_and_comments(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and nxt == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        if ch in ('"', "'"):
            quote = ch
            i += 1
            while i < n:
                if text[i] == "\\":
                    i += 2
                    continue
                if text[i] == quote:
                    i += 1
                    break
                i += 1
            out.append('""')
            continue
        out.append(ch)
        i += 1
    return "".join(out)


for cpp_path in sorted((LINUX_DIR / "src").glob("*.*")):
    code = strip_cpp_strings_and_comments(cpp_path.read_text(encoding="utf-8"))
    stack: list[str] = []
    balanced = True
    for ch in code:
        if ch in pairs:
            stack.append(ch)
        elif ch in closing:
            if not stack or stack[-1] != closing[ch]:
                balanced = False
                break
            stack.pop()
    if not balanced or stack:
        fail(f"{cpp_path.name}: unbalanced delimiters (unclosed={stack[:5]})")

# Diagnostics hot-path guard / no raw secret logging heuristic.
diag_cpp = (LINUX_DIR / "src/Diagnostics.cpp").read_text(encoding="utf-8")
uds_cpp = (LINUX_DIR / "src/UdsIpcClient.cpp").read_text(encoding="utf-8")
check("statm" in diag_cpp, "Diagnostics.cpp must sample /proc/self/statm")
check("linux-debug.jsonl" in diag_cpp, "Diagnostics.cpp must write linux-debug.jsonl")
check("enabled()" in diag_cpp or "m_enabled" in diag_cpp, "Diagnostics.cpp missing enabled guard")
for line_no, line in enumerate(uds_cpp.splitlines(), 1):
    if any(tag in line for tag in ("qCDebug", "qCWarning", "qCInfo", "qDebug")):
        check("bootToken" not in line, f"UdsIpcClient.cpp:{line_no}: token must not be logged")
        check("m_bootToken" not in line, f"UdsIpcClient.cpp:{line_no}: token must not be logged")

# --- CMake validation ---------------------------------------------------------------------
cmake = (LINUX_DIR / "CMakeLists.txt").read_text(encoding="utf-8")
for component in ("Core", "Gui", "Widgets", "Quick", "QuickControls2", "QuickWidgets", "Qml", "Network", "LinguistTools"):
    check(re.search(r"find_package\(Qt6\s+[0-9.]+\s+REQUIRED\s+COMPONENTS[^)]*\b" + re.escape(component) + r"\b", cmake, re.S) is not None,
          f"CMakeLists.txt: find_package(Qt6) missing component {component}")
for target in ("Qt6::Core", "Qt6::QuickWidgets", "Qt6::QuickControls2", "Qt6::Qml", "Qt6::Network"):
    check(target in cmake, f"CMakeLists.txt: missing link target {target}")
check("QT_NO_KEYWORDS" in cmake, "CMakeLists.txt: QT_NO_KEYWORDS compile definition missing")
check("qt_add_resources" in cmake and 'PREFIX "/qml"' in cmake, "CMakeLists.txt: QML resources not embedded under /qml")
check("qt_add_translations" in cmake and "oneagent_zh_CN.ts" in cmake and "oneagent_en_US.ts" in cmake,
      "CMakeLists.txt: translations wiring incomplete")
check("STATIC_LIBRARY" in cmake, "CMakeLists.txt: static Qt guard missing")
# Ensure no active -static flag in target_link_options/link_libraries.
active_lines = [ln for ln in cmake.splitlines() if not ln.lstrip().startswith("#")]
active = "\n".join(active_lines)
check("-static" not in active, "CMakeLists.txt: active -static linkage is forbidden")
check("QT_STATIC" not in active, "CMakeLists.txt: QT_STATIC linkage is forbidden")
for path in sorted((LINUX_DIR / "qml").glob("*.qml")):
    check(f"qml/{path.name}" in cmake, f"CMakeLists.txt: qml/{path.name} not listed in qt_add_resources")
for src_file in ["src/main.cpp", "src/AppController.cpp", "src/MainWindow.cpp", "src/TerminalPanel.cpp",
                 "src/UdsIpcClient.cpp", "src/DaemonLauncher.cpp", "src/Diagnostics.cpp", "src/ThemeTokens.cpp"]:
    check(src_file in cmake, f"CMakeLists.txt: {src_file} not listed in ONEAGENT_SOURCES")

# --- Shell script validation --------------------------------------------------------------
script = LINUX_DIR / "scripts/build_appimage.sh"
check(script.is_file(), "build_appimage.sh missing")
if script.is_file():
    result = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
    check(result.returncode == 0, f"build_appimage.sh syntax error: {result.stderr.strip()}")
    text = script.read_text(encoding="utf-8")
    check("set -euo pipefail" in text, "build_appimage.sh: missing strict mode")
    check("CGO_ENABLED=0" in text and "GOOS=linux" in text, "build_appimage.sh: daemon build must use CGO_ENABLED=0 GOOS=linux")
    check("18 * 1024 * 1024" in text, "build_appimage.sh: 18 MB daemon budget check missing")
    check("libQt6Core" in text, "build_appimage.sh: dynamic Qt linkage check missing")
    check("NOTICE.md" in text and "LGPL-3" in text, "build_appimage.sh: license notices not staged")
    check("usr/lib/oneagent/oneagent" in text or "usr/lib/" in text, "build_appimage.sh: daemon install path missing")
    check("appimagetool" in text, "build_appimage.sh: appimagetool invocation missing")
    # Validate the embedded AppRun shell script syntax.
    match = re.search(r"cat > \"\$APPDIR/AppRun\" <<'EOF'\n(.*?)\nEOF\n", text, re.S)
    check(match is not None, "build_appimage.sh: AppRun heredoc missing")
    if match:
        with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False) as tmp:
            tmp.write(match.group(1) + "\n")
            tmp_name = tmp.name
        try:
            result = subprocess.run(["bash", "-n", tmp_name], capture_output=True, text=True)
            check(result.returncode == 0, f"AppRun syntax error: {result.stderr.strip()}")
        finally:
            Path(tmp_name).unlink(missing_ok=True)

# --- Report -------------------------------------------------------------------------------
print("OneAgent Linux client static check")
print(f"  root: {ROOT}")
print(f"  collected source strings: {sum(len(set(v)) for v in collected.values())} across {len(collected)} contexts")
for n in NOTES:
    print(f"  note: {n}")
if FAILURES:
    print(f"FAILED ({len(FAILURES)}):")
    for f in FAILURES:
        print(f"  - {f}")
    sys.exit(1)
print("PASS: all static checks succeeded")
