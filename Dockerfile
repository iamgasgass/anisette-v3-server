# The Android Apple Music ADI libraries used by anisette-v3-server are
# rejected by GrandSlam since November 2026 (finishMachineProvisioning
# answers -29003 "possible environment mismatch"). Serve anisette from
# anisette-server-rs instead, which runs Apple's macOS ADI (bundled and
# SHA-256 verified in the image) under emulation, like the Mac-based
# public servers that still work.
FROM ghcr.io/fdkevin0/anisette-server-rs:0.2.1
EXPOSE 6969
CMD ["--backend", "macos", "--listen", "0.0.0.0:6969"]
