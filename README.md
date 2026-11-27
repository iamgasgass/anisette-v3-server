## This fork: macOS ADI on Render (since November 2026)

Apple's GrandSlam now rejects provisioning data made with the Android
Apple Music ADI libraries that anisette-v3-server uses
(`finishMachineProvisioning` answers `-29003 "possible environment
mismatch"`, for every library version back to 2021), and it rejects
sign-ins whose client info says `macOS;`.

So this branch (`claude/macos-adi-backend`) does not build the D server.
The `Dockerfile` instead runs:

* [anisette-server-rs](https://github.com/fdkevin0/anisette-server-rs) with
  its **macOS** backend (Apple's macOS 26.7.1 `adid`, bundled and SHA-256
  verified in the image, run under emulation) on `127.0.0.1:7000`;
* `proxy/proxy.py` on `$PORT` (6969), which advertises the
  `<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>`
  identity (user agent `akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0`), adds
  the `X-Apple-I-MD-RINFO` field that standard V3 clients (SideStore,
  AltServer) do not send, and passes everything else through.

Endpoints: `GET /` (V1), `GET /v3/client_info`, WebSocket
`/v3/provisioning_session`, `POST /v3/get_headers`.

Responses match ani.jkcoxson.com field for field (V1 `X-Apple-I-MD-RINFO`
33883392 and time zone GMT, V3 `get_headers` RINFO 17106176,
`Content-Type: application/json`), except the machine-specific values
(`X-Apple-I-MD`, `-M`, `-LU`, `X-Mme-Device-Id`).

Environment variables (all optional):

| Variable | Default | Meaning |
|---|---|---|
| `PORT` | 6969 | public port |
| `ANISETTE_CLIENT_INFO` / `ANISETTE_USER_AGENT` | Mac OS X 10.12.6 identity | advertised identity |
| `ANISETTE_V1_RINFO` / `ANISETTE_V1_TIMEZONE` | 33883392 / GMT | V1 overrides (empty = upstream value) |
| `ANISETTE_HEADERS_RINFO` | 17106176 | RINFO in `/v3/get_headers` (empty = upstream value) |
| `ANISETTE_RINFO` | 67437824 | RINFO injected into V3 provisioning if not learned from upstream |
| `KEEPALIVE` / `KEEPALIVE_SECONDS` | 1 / 600 | ping `RENDER_EXTERNAL_URL` so the free instance does not sleep |
| `SELFTEST` | 0 | 1 = full V3 provisioning test against Apple at startup |

Emulated ADI calls have a fixed 5 s budget and the free instance has ~0.1
CPU, so the proxy runs emulator work (V1, `get_headers`, provisioning
steps) one request at a time.

# anisette-v3-server

A supposedly lighter alternative to [omnisette-server](https://github.com/SideStore/omnisette-server)

Like `omnisette-server`, it supports both currently supported SideStore's protocols (anisette-v1 and 
anisette-v3) but it can also be used with AltServer-Linux.

## Run using Docker

```bash
docker run -d --restart always --name anisette-v3 -p 6969:6969 --volume anisette-v3_data:/home/Alcoholic/.config/anisette-v3/lib/ dadoum/anisette-v3-server
```

## Compile using dub

```bash
apt update && apt install --no-install-recommends -y ca-certificates ldc git clang dub libz-dev libssl-dev
git clone https://github.com/Dadoum/anisette-v3-server.git; cd anisette-v3-server
DC=ldc2 dub build -c "static" --build-mode allAtOnce -b release --compiler=ldc2
stat anisette-v3-server
```

## Build the Docker image locally

The GitHub Actions workflow publishes `dadoum/anisette-v3-server` for `linux/386`, `linux/amd64`, and `linux/arm64/v8` only. `linux/arm/v7` is not built by Actions because LDC builds under QEMU are unreliable for that target.

If you need an ARMv7 image, build it locally on a native ARMv7 system or other environment that can produce a compatible binary:

```bash
docker buildx build --platform linux/arm/v7 -t dadoum/anisette-v3-server:armv7 .
```

## Ansible

If you want to quickly setup anisette-v3 with ansible, just use the setup-anisette-v3-ansible.yaml playbook.
Setup your inventory and choose your desired host in the playbook. Tweak your parameters/ansible.cfg for the remote_user you use. Requires root.
```bash
ansible-playbook -i inventory setup-anisette-v3-ansible.yaml -k
```