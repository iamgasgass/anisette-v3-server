#!/bin/bash
# Supervised anisette-server-rs (macOS ADI) on localhost:7000 + front proxy
# on $PORT. The free Render instance has ~0.1 CPU and the emulator gives
# each native call a 5 s budget, so nothing else runs until the ADI server
# has provisioned and is listening.
set -u
backend_up() { (exec 3<>/dev/tcp/127.0.0.1/7000) 2>/dev/null; }
(
  while true; do
    anisette-server --backend macos --listen 127.0.0.1:7000
    echo "anisette-server exited with status $?, restarting in 5s"
    sleep 5
  done
) &
until backend_up; do sleep 1; done
echo "anisette-server is up, starting proxy on port ${PORT:-6969}"
python3 /opt/proxy/proxy.py &
PROXY=$!
# Optional one-shot self-test of the full V3 flow against Apple (SELFTEST=1).
[ "${SELFTEST:-0}" = "1" ] && ( sleep 30; python3 /opt/proxy/selftest.py "127.0.0.1:${PORT:-6969}" http 2>&1 | sed 's/^/SELFTEST /' ) &
wait "$PROXY"
echo "proxy exited, stopping container"
exit 1
