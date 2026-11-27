#!/bin/bash
# Run anisette-server-rs (macOS ADI) on localhost and the front proxy on $PORT.
set -u
anisette-server --backend macos --listen 127.0.0.1:7000 &
until python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:7000/v3/client_info')" 2>/dev/null; do sleep 1; done
python3 /opt/proxy/proxy.py &
# One-shot self-test of the full V3 flow against Apple, through the proxy.
( sleep 5; python3 /opt/proxy/selftest.py "127.0.0.1:${PORT:-6969}" http 2>&1 | sed 's/^/SELFTEST /' ) &
wait -n
echo "a process exited, stopping container"
exit 1
