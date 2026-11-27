# The Android Apple Music ADI libraries used by anisette-v3-server are
# rejected by GrandSlam since November 2026 (finishMachineProvisioning
# answers -29003 "possible environment mismatch"). Serve anisette from
# anisette-server-rs instead, which runs Apple's macOS ADI (bundled and
# SHA-256 verified in the image) under emulation, behind a small proxy
# (proxy/proxy.py) that advertises the "Mac OS X" identity and supplies
# the RINFO the macOS backend needs from standard V3 clients.
FROM ghcr.io/fdkevin0/anisette-server-rs:0.2.1
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates python3 python3-aiohttp python3-requests python3-websockets \
 && rm -rf /var/lib/apt/lists/*
COPY proxy/ /opt/proxy/
# Apple Root CA (SHA-256 B0B1730E...1001F024) for gsa.apple.com, used by the self-test.
RUN cat /etc/ssl/certs/ca-certificates.crt /opt/proxy/apple-root-ca.pem > /opt/proxy/ca-with-apple.pem
USER 10001:10001
ENV PORT=6969
EXPOSE 6969
ENTRYPOINT ["/opt/proxy/start.sh"]
CMD []
