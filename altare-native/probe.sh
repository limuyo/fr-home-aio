#!/usr/bin/env bash
set -euo pipefail

PORT_WEB="${PORT_WEB:-24444}"
PORT_PROXY="${PORT_PROXY:-24443}"

echo "=== Altare Native Sandbox Probe ==="
echo "Date: $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
echo "Arch: $(uname -m)"
echo "Kernel: $(uname -r)"

if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  echo "OS: ${PRETTY_NAME:-unknown}"
else
  echo "OS: unknown (/etc/os-release missing)"
fi

echo "--- CPU ---"
if command -v nproc >/dev/null 2>&1; then
  echo "nproc: $(nproc)"
elif [[ -r /proc/cpuinfo ]]; then
  echo "cpu cores: $(grep -c '^processor' /proc/cpuinfo || echo unknown)"
fi
if [[ -r /sys/fs/cgroup/cpu.max ]]; then
  echo "cgroup v2 cpu.max: $(cat /sys/fs/cgroup/cpu.max)"
fi

echo "--- Memory ---"
if command -v free >/dev/null 2>&1; then
  free -h
else
  head -n 3 /proc/meminfo 2>/dev/null || echo "free/meminfo unavailable"
fi

echo "--- Disk (/) ---"
df -h /

echo "--- Container / Init Check ---"
PID1_COMM="unknown"
if [[ -r /proc/1/comm ]]; then
  PID1_COMM="$(cat /proc/1/comm)"
elif command -v ps >/dev/null 2>&1; then
  PID1_COMM="$(ps -p 1 -o comm= 2>/dev/null | tr -d '[:space:]' || echo unknown)"
fi
echo "PID 1: ${PID1_COMM}"
if [[ "$PID1_COMM" == "systemd" ]]; then
  echo "Container hint: looks like full VM or systemd-enabled container"
else
  echo "Container hint: non-systemd container / sandbox environment"
fi

echo "--- Host Tool & Device Capabilities (read-only) ---"
for cmd in systemctl docker sysctl node npm python3 curl git unzip tar ffmpeg; do
  if command -v "$cmd" >/dev/null 2>&1; then
    echo "  [present] ${cmd}: $(command -v "$cmd")"
  else
    echo "  [absent]  ${cmd}"
  fi
done
if command -v node >/dev/null 2>&1; then
  echo "  node version: $(node -v 2>/dev/null || echo unknown)"
fi
if [[ -e /dev/net/tun ]]; then
  echo "  [present] /dev/net/tun"
else
  echo "  [absent]  /dev/net/tun"
fi

echo "--- Local Port Bind Check (TCP & UDP) ---"
if command -v python3 >/dev/null 2>&1; then
  python3 - "$PORT_WEB" "$PORT_PROXY" << 'PY'
import socket
import sys

def test_bind(proto, port):
    sock_type = socket.SOCK_STREAM if proto == "TCP" else socket.SOCK_DGRAM
    s = socket.socket(socket.AF_INET, sock_type)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        s.bind(("0.0.0.0", port))
        print(f"  [OK]   {proto} :{port} bindable")
    except OSError as e:
        print(f"  [FAIL] {proto} :{port} -> {e}")
    finally:
        s.close()

for arg in sys.argv[1:]:
    try:
        p = int(arg)
    except ValueError:
        print(f"  [SKIP] invalid port: {arg}")
        continue
    test_bind("TCP", p)
    test_bind("UDP", p)
PY
else
  echo "  [SKIP] python3 not found; cannot run socket bind test"
fi

echo "--- External UDP Forwarding Verification Hint ---"
echo "Run this on the sandbox, then send a UDP packet from your PC (e.g. 'echo hi | nc -u -w2 <SERVER_HOST> ${PORT_PROXY}') before enabling Hysteria2: python3 -c \"import socket; s=socket.socket(2,2); s.bind(('0.0.0.0',${PORT_PROXY})); print('UDP_FROM', s.recvfrom(1024))\""
echo "=== Probe Complete ==="
