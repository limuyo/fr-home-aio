#!/usr/bin/env python3
"""Fast automated repository audit script for fr-home-aio."""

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

REPO_ROOT = Path(__file__).resolve().parent.parent

REQUIRED_FILES = [
    "docker-compose.yml",
    ".env.example",
    "deploy.sh",
    "ctl.sh",
    "backup.sh",
    ".gitignore",
    "README.md",
    "MUSE_GUIDE.md",
    "templates/stash-config.yml.tmpl",
    "templates/portal-index.html.tmpl",
    "templates/hysteria.yaml.tmpl",
    "templates/sillytavern-config.yaml",
    "templates/xray-config.json.tmpl",
    "templates/Caddyfile.tmpl",
    "templates/lrr.conf",
    "templates/sysctl-proxy.conf",
]

YAML_FILES = [
    "docker-compose.yml",
    "templates/stash-config.yml.tmpl",
    "templates/hysteria.yaml.tmpl",
    "templates/sillytavern-config.yaml",
]

EXEC_SCRIPTS = ["deploy.sh", "ctl.sh", "backup.sh"]

HEAVY_ON_DEMAND_SERVICES = (
    "stash",
    "kavita",
    "lanraragi",
    "audiobookshelf",
    "sillytavern",
    "kikoeru",
)

SECRET_PATTERNS = [
    ("Google API Key (AIza...)", re.compile(r"AIza[0-9A-Za-z_\-]{35}")),
    ("Secret API Key (sk-...)", re.compile(r"\bsk-(?:proj-|or-v1-|ant-)?[A-Za-z0-9_\-]{20,}\b")),
    ("GitHub Token (ghp_...)", re.compile(r"\bghp_[A-Za-z0-9]{36}\b")),
    ("Unescaped bcrypt hash", re.compile(r"(?<!\$)\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}")),
]

SKIP_DIRS = {".git", "__pycache__", ".venv", "venv", "node_modules"}
SKIP_FILES = {"check_repo.py"}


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
        # Very basic unbalanced quote check on non-comment lines
        if stripped.startswith("- "):
            continue
        if ":" not in stripped and not line.startswith(" "):
            errors.append(f"{rel_path}:{lineno}: missing ':' in top-level mapping line")
    return errors


def parse_yaml_file(path: Path) -> tuple[bool, object | None, str]:
    rel = path.relative_to(REPO_ROOT).as_posix()
    text = path.read_text(encoding="utf-8", errors="replace")
    if yaml is not None:
        try:
            data = yaml.safe_load(text)
            return True, data, "PyYAML"
        except Exception as exc:
            return False, None, f"{rel}: YAML parse error: {exc}"
    errs = fallback_yaml_check(text, rel)
    if errs:
        return False, None, "; ".join(errs)
    return True, None, "fallback"


def check_compose_constraints(compose_path: Path) -> list[str]:
    """Check <= 5 exposed ports, mem_limit on every service, caddy pinned to 172.28.0.10, no homepage, and profiles on heavy services."""
    errors: list[str] = []
    text = compose_path.read_text(encoding="utf-8", errors="replace")

    if yaml is not None:
        try:
            data = yaml.safe_load(text)
        except Exception as exc:
            return [f"docker-compose.yml parse failed: {exc}"]
        if not isinstance(data, dict) or not isinstance(data.get("services"), dict):
            return ["docker-compose.yml missing top-level 'services' mapping"]

        services: dict = data["services"]
        if "homepage" in services:
            errors.append("forbidden service 'homepage' found in docker-compose.yml (use zero-container Caddy static portal)")

        exposed_ports: list[str] = []
        for svc_name, svc in services.items():
            if not isinstance(svc, dict):
                continue
            if "mem_limit" not in svc:
                errors.append(f"service '{svc_name}' missing 'mem_limit'")
            if svc_name in HEAVY_ON_DEMAND_SERVICES:
                profiles = svc.get("profiles")
                if not isinstance(profiles, list) or not profiles:
                    errors.append(f"heavy service '{svc_name}' must define non-empty 'profiles' (on-demand only)")
            ports = svc.get("ports")
            if isinstance(ports, list):
                for p in ports:
                    exposed_ports.append(f"{svc_name}:{p}")
        if len(exposed_ports) > 5:
            errors.append(f"exposed ports count is {len(exposed_ports)} (> 5): {exposed_ports}")

        caddy = services.get("caddy")
        if not isinstance(caddy, dict):
            errors.append("service 'caddy' not found in docker-compose.yml")
        else:
            caddy_dump = json.dumps(caddy.get("networks", {}))
            if "172.28.0.10" not in caddy_dump:
                errors.append("service 'caddy' is not pinned to IP 172.28.0.10")
        return errors

    # Fallback text-based parser when PyYAML is not installed
    in_services = False
    current_service: str | None = None
    services_indent: int | None = None
    svc_has_mem: dict[str, bool] = {}
    svc_has_profiles: dict[str, bool] = {}
    in_ports = False
    ports_indent: int | None = None
    port_count = 0
    caddy_block_lines: list[str] = []

    for raw in text.splitlines():
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        stripped = raw.strip()

        if indent == 0:
            in_services = stripped == "services:"
            current_service = None
            in_ports = False
            services_indent = None
            continue

        if in_services:
            if services_indent is None:
                services_indent = indent
            if indent == services_indent and stripped.endswith(":"):
                current_service = stripped[:-1].strip()
                svc_has_mem[current_service] = False
                svc_has_profiles[current_service] = False
                in_ports = False
                continue
            if current_service is not None:
                if current_service == "caddy":
                    caddy_block_lines.append(stripped)
                if stripped.startswith("mem_limit:"):
                    svc_has_mem[current_service] = True
                if stripped.startswith("profiles:"):
                    svc_has_profiles[current_service] = True
                if stripped == "ports:":
                    in_ports = True
                    ports_indent = indent
                    continue
                if in_ports:
                    if indent > (ports_indent or 0) and stripped.startswith("-"):
                        port_count += 1
                    elif indent <= (ports_indent or 0):
                        in_ports = False

    if "homepage" in svc_has_mem:
        errors.append("forbidden service 'homepage' found in docker-compose.yml (use zero-container Caddy static portal)")

    for svc_name, has_mem in svc_has_mem.items():
        if not has_mem:
            errors.append(f"service '{svc_name}' missing 'mem_limit'")
        if svc_name in HEAVY_ON_DEMAND_SERVICES and not svc_has_profiles.get(svc_name, False):
            errors.append(f"heavy service '{svc_name}' must define 'profiles' (on-demand only)")
    if port_count > 5:
        errors.append(f"exposed ports count is {port_count} (> 5)")
    if "caddy" not in svc_has_mem:
        errors.append("service 'caddy' not found in docker-compose.yml")
    elif not any("172.28.0.10" in ln for ln in caddy_block_lines):
        errors.append("service 'caddy' is not pinned to IP 172.28.0.10")
    return errors


def check_secrets() -> list[str]:
    errors: list[str] = []
    for root, dirs, files in os.walk(REPO_ROOT):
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
            rel = fpath.relative_to(REPO_ROOT).as_posix()
            for label, pattern in SECRET_PATTERNS:
                for match in pattern.finditer(content):
                    snippet = match.group(0)
                    line_no = content.count("\n", 0, match.start()) + 1
                    errors.append(f"{rel}:{line_no}: possible leaked {label}: {snippet[:12]}...")
    return errors


def check_port_and_template_policies() -> list[str]:
    """Verify no 80/443 port bindings and correct placeholder syntax in templates."""
    errors: list[str] = []

    # (a) NO PORT_PROXY=443 or 443:443 / 80:80 in .env.example or docker-compose.yml
    env_example = REPO_ROOT / ".env.example"
    if env_example.is_file():
        env_text = env_example.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(env_text.splitlines(), 1):
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            if re.match(r"^PORT_PROXY\s*=\s*443\b", stripped):
                errors.append(f".env.example:{lineno}: forbidden PORT_PROXY=443")

    compose_path = REPO_ROOT / "docker-compose.yml"
    if compose_path.is_file():
        compose_text = compose_path.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(compose_text.splitlines(), 1):
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            if re.search(r"(?:443:443|80:80)", stripped):
                errors.append(f"docker-compose.yml:{lineno}: forbidden 443:443 or 80:80 mapping")
            if re.search(r"PORT_PROXY\s*=\s*443\b", stripped):
                errors.append(f"docker-compose.yml:{lineno}: forbidden PORT_PROXY=443")

    # (b) templates/Caddyfile.tmpl uses {$PORT_WEB} and no ${PORT_
    caddy_tmpl = REPO_ROOT / "templates/Caddyfile.tmpl"
    if caddy_tmpl.is_file():
        caddy_text = caddy_tmpl.read_text(encoding="utf-8", errors="replace")
        if "{$PORT_WEB}" not in caddy_text:
            errors.append("templates/Caddyfile.tmpl: missing '{$PORT_WEB}'")
        if "${PORT_" in caddy_text:
            errors.append("templates/Caddyfile.tmpl: contains forbidden '${PORT_' (use '{$PORT_...}')")

    # (c) templates/portal-index.html.tmpl uses __PORT_WEB__ and no ${PORT_
    portal_tmpl = REPO_ROOT / "templates/portal-index.html.tmpl"
    if portal_tmpl.is_file():
        portal_text = portal_tmpl.read_text(encoding="utf-8", errors="replace")
        if "__PORT_WEB__" not in portal_text:
            errors.append("templates/portal-index.html.tmpl: missing '__PORT_WEB__'")
        if "${PORT_" in portal_text:
            errors.append("templates/portal-index.html.tmpl: contains forbidden '${PORT_' (use '__PORT_...__')")

    return errors


def main() -> int:
    t0 = time.perf_counter()
    failures: list[str] = []
    checks_passed = 0

    # 1. Required files + executable scripts + bash -n
    for rel in REQUIRED_FILES:
        p = REPO_ROOT / rel
        if not p.is_file():
            failures.append(f"MISSING: {rel}")
        else:
            checks_passed += 1

    for rel in EXEC_SCRIPTS:
        p = REPO_ROOT / rel
        if not p.is_file():
            continue
        mode = p.stat().st_mode
        if not (mode & stat.S_IXUSR):
            failures.append(f"NOT EXECUTABLE: {rel} (run chmod +x {rel})")
        else:
            checks_passed += 1
        res = subprocess.run(
            ["bash", "-n", str(p)],
            capture_output=True,
            text=True,
            check=False,
        )
        if res.returncode != 0:
            failures.append(f"BASH SYNTAX ERROR in {rel}: {res.stderr.strip()}")
        else:
            checks_passed += 1

    # 2. YAML parsing checks
    for rel in YAML_FILES:
        p = REPO_ROOT / rel
        if not p.is_file():
            continue
        ok, _data, info = parse_yaml_file(p)
        if not ok:
            failures.append(f"YAML INVALID: {info}")
        else:
            checks_passed += 1

    # 3. xray-config.json.tmpl JSON check with __PORT_PROXY__ -> 24443
    xray_path = REPO_ROOT / "templates/xray-config.json.tmpl"
    if xray_path.is_file():
        rendered = xray_path.read_text(encoding="utf-8", errors="replace").replace(
            "__PORT_PROXY__", "24443"
        )
        try:
            json.loads(rendered)
            checks_passed += 1
        except json.JSONDecodeError as exc:
            failures.append(f"JSON INVALID: templates/xray-config.json.tmpl: {exc}")

    # 4. docker-compose.yml policy checks
    compose_path = REPO_ROOT / "docker-compose.yml"
    if compose_path.is_file():
        c_errs = check_compose_constraints(compose_path)
        if c_errs:
            failures.extend(f"COMPOSE: {e}" for e in c_errs)
        else:
            checks_passed += 1

    # 5. Port & template placeholder policies
    p_errs = check_port_and_template_policies()
    if p_errs:
        failures.extend(f"POLICY: {e}" for e in p_errs)
    else:
        checks_passed += 1

    # 6. Secret leak scan
    s_errs = check_secrets()
    if s_errs:
        failures.extend(f"SECRET: {e}" for e in s_errs)
    else:
        checks_passed += 1

    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    parser_mode = "PyYAML" if yaml is not None else "stdlib-fallback"
    print(f"[audit] mode={parser_mode} passed={checks_passed} failed={len(failures)} time={elapsed_ms:.1f}ms")
    if failures:
        for f in failures:
            print(f"  FAIL: {f}")
        return 1
    print("  OK: all repository checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
