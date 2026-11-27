#!/bin/sh
# Diagnostic: run the v3 provisioning flow against the reference server and ourselves.
( sleep 25

  python3 /opt/diag/libtest.py 2>&1 | grep --line-buffered LIBTEST
) &
exec /opt/anisette-v3-server "$@"
