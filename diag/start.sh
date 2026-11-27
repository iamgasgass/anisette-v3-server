#!/bin/sh
# Diagnostic: run the v3 provisioning flow against the reference server and ourselves.
( sleep 25
  echo "DIAG ===== ani.jkcoxson.com"; python3 /opt/diag/v3test.py ani.jkcoxson.com https 2>&1 | sed 's/^/DIAG ref: /'
  echo "DIAG ===== local"; python3 /opt/diag/v3test.py 127.0.0.1:6969 http 2>&1 | sed 's/^/DIAG local: /'
) &
exec /opt/anisette-v3-server "$@"
