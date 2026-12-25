#!/usr/bin/env python3
"""Fast automated audit script for fr-home-aio Altare Native edition."""

from __future__ import annotations

import json
import os
import re
import stat
import subprocess
import sys
import time
from pathlib import Path

try:
    import yaml  # type: ignore
except ImportError:
    yaml = None

ALTARE_ROOT = Path(__file__).resolve().parent.parent

REQUIRED_FILES = [
    "probe.sh",
    "install.sh",
    "ctl.sh",
    "start.sh",
    "backup.sh",
    ".env.example",
    "README.md",
    "MUSE_GUIDE.md",
    "templates/Caddyfile.portal.tmpl",
    "templates/Caddyfile.tavern.tmpl",
    "templates/portal-index.html.tmpl",
    "templates/xray-config.json.tmpl",
    "templates/hysteria.yaml.tmpl",
    "templates/sillytavern-config.yaml",
    "templates/stash-config.yml.tmpl",
    "audit/check_altare.py",
]

ALL_SCRIPTS = ["probe.sh", "install.sh", "ctl.sh", "start.sh", "backup.sh"]
NO_SYSTEM_CMD_SCRIPTS = ["install.sh", "ctl.sh", "start.sh", "backup.sh"]

FORBIDDEN_CMD_PATTERNS = [
    ("docker command", re.compile(r"\bdocker\b")),
    ("systemctl command", re.compile(r"\bsystemctl\b")),
    ("modprobe zram", re.compile(r"modprobe\s+zram")),
    ("sysctl -w", re.compile(r"sysctl\s+-w")),
    ("sysctl --system", re.compile(r"sysctl\s+--system")),
]

YAML_TEMPLATES = [
    "templates/hysteria.yaml.tmpl",
    "templates/sillytavern-config.yaml",
    "templates/stash-config.yml.tmpl",
]

SECRET_PATTERNS = [
    ("Google API Key (AIza...)", re.compile(r"AIza[0-9A-Za-z_\-]{35}")),
    ("Secret API Key (sk-...)", re.compile(r"\bsk-(?:proj-|or-v1-|ant-)?[A-Za-z0-9_\-]{20,}\b")),
    ("GitHub Token (ghp_...)", re.compile(r"\bghp_[A-Za-z0-9]{36}\b")),
    ("Unescaped bcrypt hash", re.compile(r"(?<!\$)\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}")),
]

SKIP_DIRS = {".git", "__pycache__", ".venv", "venv", "node_modules"}
SKIP_FILES = {"check_altare.py"}


def fallback_yaml_check(text: str, rel_path: str) -> list[str]:
    """Minimal stdlib YAML sanity validator when PyYAML is unavailable."""
    errors: list[str] = []
    for lineno, raw in enumerate(text.splitlines(), 1):
        line = raw.rstrip("\r\n")
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or stripped in ("---", "..."):
            continue
        if "\t" in line[: len(line) - len(line.lstrip())]:
            errors.append(f"{rel_path}:{lineno}: tab character used for indentation")
        if stripped.startswith("- "):
            continue
        if ":" not in stripped and not line.startswith(" "):
            errors.append(f"{rel_path}:{lineno}: missing ':' in top-level mapping line")
    return errors


def check_required_files() -> list[str]:
    errors: list[str] = []
    for rel in REQUIRED_FILES:
        if not (ALTARE_ROOT / rel).is_file():
            errors.append(f"missing required file: {rel}")
    return errors


def check_scripts_exec_and_syntax() -> list[str]:
    errors: list[str] = []
    for rel in ALL_SCRIPTS:
        path = ALTARE_ROOT / rel
        if not path.is_file():
            errors.append(f"{rel}: file not found")
            continue
        mode = path.stat().st_mode
        if not (mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)):
            errors.append(f"{rel}: not executable (missing chmod +x)")
        proc = subprocess.run(
            ["bash", "-n", str(path)],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            msg = (proc.stderr or proc.stdout).strip().replace("\n", " | ")
            errors.append(f"{rel}: bash -n failed: {msg}")
    return errors


def check_no_forbidden_commands() -> list[str]:
    errors: list[str] = []
    for rel in NO_SYSTEM_CMD_SCRIPTS:
        path = ALTARE_ROOT / rel
        if not path.is_file():
            continue
        for lineno, raw in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            stripped = raw.lstrip()
            if not stripped or stripped.startswith("#"):
                continue
            code_part = stripped.split("#", 1)[0]
            for label, pat in FORBIDDEN_CMD_PATTERNS:
                if pat.search(code_part):
                    errors.append(f"{rel}:{lineno}: forbidden {label}: {stripped[:100]}")
    return errors


def check_env_example() -> list[str]:
    errors: list[str] = []
    path = ALTARE_ROOT / ".env.example"
    if not path.is_file():
        return [".env.example: file not found"]
    text = path.read_text(encoding="utf-8", errors="replace")
    has_proxy_zero = False
    has_hy2_zero = False
    for lineno, raw in enumerate(text.splitlines(), 1):
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if re.match(r"^ENABLE_PROXY\s*=\s*0\b", stripped):
            has_proxy_zero = True
        if re.match(r"^ENABLE_HY2\s*=\s*0\b", stripped):
            has_hy2_zero = True
        if re.match(r"^PORT_PROXY\s*=\s*443\b", stripped):
            errors.append(f".env.example:{lineno}: forbidden PORT_PROXY=443")
        if re.match(r"^PORT_WEB\s*=\s*(?:80|443)\b", stripped):
            errors.append(f".env.example:{lineno}: forbidden privileged PORT_WEB ({stripped})")
    if not has_proxy_zero:
        errors.append(".env.example: must set ENABLE_PROXY=0 by default")
    if not has_hy2_zero:
        errors.append(".env.example: must set ENABLE_HY2=0 by default")
    return errors


def check_caddy_templates() -> list[str]:
    errors: list[str] = []
    for rel in ("templates/Caddyfile.portal.tmpl", "templates/Caddyfile.tavern.tmpl"):
        path = ALTARE_ROOT / rel
        if not path.is_file():
            errors.append(f"{rel}: file not found")
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        if ":__PORT_WEB__" not in text:
            errors.append(f"{rel}: must bind ':__PORT_WEB__'")
        if "127.0.0.1:" not in text:
            errors.append(f"{rel}: must proxy to '127.0.0.1:'")
        if "172.28." in text:
            errors.append(f"{rel}: forbidden Docker bridge IP '172.28.' found")
        if "basic_auth" not in text:
            errors.append(f"{rel}: missing 'basic_auth' directive")
    return errors


def check_portal_html() -> list[str]:
    errors: list[str] = []
    rel = "templates/portal-index.html.tmpl"
    path = ALTARE_ROOT / rel
    if not path.is_file():
        return [f"{rel}: file not found"]
    size = path.stat().st_size
    if size >= 5120:
        errors.append(f"{rel}: size is {size} bytes (must be < 5120)")
    text = path.read_text(encoding="utf-8", errors="replace")
    if "__PORT_WEB__" not in text:
        errors.append(f"{rel}: missing '__PORT_WEB__' placeholder")
    if "${PORT_" in text:
        errors.append(f"{rel}: contains forbidden '${{PORT_' syntax")
    return errors


def check_xray_json() -> list[str]:
    rel = "templates/xray-config.json.tmpl"
    path = ALTARE_ROOT / rel
    if not path.is_file():
        return [f"{rel}: file not found"]
    raw = path.read_text(encoding="utf-8", errors="replace")
    rendered = raw.replace("__PORT_PROXY__", "25002")
    try:
        json.loads(rendered)
    except Exception as exc:
        return [f"{rel}: invalid JSON after replacing __PORT_PROXY__ with 25002: {exc}"]
    return []


def check_yaml_templates() -> list[str]:
    errors: list[str] = []
    for rel in YAML_TEMPLATES:
        path = ALTARE_ROOT / rel
        if not path.is_file():
            errors.append(f"{rel}: file not found")
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        if yaml is not None:
            try:
                yaml.safe_load(text)
            except Exception as exc:
                errors.append(f"{rel}: YAML parse error: {exc}")
        else:
            errors.extend(fallback_yaml_check(text, rel))
    return errors


def check_secrets() -> list[str]:
    errors: list[str] = []
    for root, dirs, files in os.walk(ALTARE_ROOT):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for fname in files:
            if fname in SKIP_FILES:
                continue
            fpath = Path(root) / fname
            if fpath.stat().st_size > 2 * 1024 * 1024:
                continue
            try:
                content = fpath.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            rel = fpath.relative_to(ALTARE_ROOT).as_posix()
            for label, pattern in SECRET_PATTERNS:
                for match in pattern.finditer(content):
                    snippet = match.group(0)
                    line_no = content.count("\n", 0, match.start()) + 1
                    errors.append(f"{rel}:{line_no}: possible leaked {label}: {snippet[:12]}...")
    return errors


def run_check(name: str, fn) -> tuple[bool, list[str]]:
    errs = fn()
    status = "PASS" if not errs else "FAIL"
    print(f"[{status}] {name}")
    for err in errs:
        print(f"       - {err}")
    return (not errs), errs


def main() -> int:
    start = time.monotonic()
    checks = [
        ("required files (16)", check_required_files),
        ("shell scripts executable & bash -n", check_scripts_exec_and_syntax),
        ("no docker/systemd/zram/sysctl in runtime scripts", check_no_forbidden_commands),
        (".env.example defaults & port safety", check_env_example),
        ("Caddy templates (:__PORT_WEB__, 127.0.0.1, basic_auth)", check_caddy_templates),
        ("portal-index.html.tmpl (<5KB, __PORT_WEB__, no ${PORT_)", check_portal_html),
        ("xray-config.json.tmpl valid JSON", check_xray_json),
        (f"YAML templates ({'PyYAML' if yaml is not None else 'stdlib fallback'})", check_yaml_templates),
        ("secret leak scan", check_secrets),
    ]

    passed = 0
    for name, fn in checks:
        ok, _ = run_check(name, fn)
        if ok:
            passed += 1

    elapsed = time.monotonic() - start
    total = len(checks)
    print(f"\nSummary: {passed}/{total} checks passed in {elapsed:.3f}s")
    return 0 if passed == total else 1


if __name__ == "__main__":
    sys.exit(main())
