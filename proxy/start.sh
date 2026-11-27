#!/bin/bash
# Front proxy on $PORT (binds immediately) + supervised anisette-server-rs
# (macOS ADI) on localhost:7000, restarted whenever it exits.
set -u
python3 /opt/proxy/proxy.py &
PROXY=$!
(
  while true; do
    anisette-server --backend macos --listen 127.0.0.1:7000
    echo "anisette-server exited with status $?, restarting in 2s"
    sleep 2
  done
) &
# One-shot self-test of the full V3 flow against Apple, through the proxy.
(
  until python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:7000/v3/client_info', timeout=5)" 2>/dev/null; do sleep 2; done
  sleep 3
  python3 /opt/proxy/selftest.py "127.0.0.1:${PORT:-6969}" http 2>&1 | sed 's/^/SELFTEST /'
) &
wait "$PROXY"
echo "proxy exited, stopping container"
exit 1
