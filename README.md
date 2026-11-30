# anisette-v3-server (macOS ADI edition)

An Anisette server for sideloading (SideStore, AltServer, GetMoreRam and other
clients) that **still works after Apple's November 2026 changes**. It runs Apple's
**macOS** ADI under emulation behind a small compatibility proxy, and its responses
match [ani.jkcoxson.com](https://ani.jkcoxson.com) field for field.

[![Build anisette](https://img.shields.io/github/actions/workflow/status/iamgasgass/anisette-v3-server/build.yml?style=flat&logo=github&logoColor=white&label=Build%20anisette)](https://github.com/iamgasgass/anisette-v3-server/actions/workflows/build.yml) [![Public server](https://img.shields.io/website?url=https%3A%2F%2Fiamgasgass-anisette.onrender.com%2Fv3%2Fclient_info&style=flat&logo=render&logoColor=white&label=Public%20server&up_message=online&down_message=offline)](https://iamgasgass-anisette.onrender.com/v3/client_info)
[![Sponsor](https://img.shields.io/static/v1?label=Sponsor&message=%E2%9D%A4&logo=GitHub&color=%23fe8e86)](https://github.com/sponsors/Dadoum)

[![Fork repository](https://img.shields.io/github/forks/iamgasgass/anisette-v3-server?style=flat&logo=github&logoColor=white&label=Fork%20repository)](https://github.com/iamgasgass/anisette-v3-server/fork)

[![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/iamgasgass/anisette-v3-server)

**Public instance:** `https://iamgasgass-anisette.onrender.com`

---

## Contents

- [Why this fork exists](#why-this-fork-exists)
- [How it works](#how-it-works)
- [Using it](#using-it)
- [API](#api)
- [Compatibility with ani.jkcoxson.com](#compatibility-with-anijkcoxsoncom)
- [Deploy on Render](#deploy-on-render)
- [Run with Docker](#run-with-docker)
- [Configuration](#configuration)
- [Free plan limits](#free-plan-limits)
- [Troubleshooting](#troubleshooting)
- [Repository layout](#repository-layout)
- [Credits](#credits)

## Why this fork exists

The original [anisette-v3-server](https://github.com/Dadoum/anisette-v3-server)
generates Anisette data with the **Android** Apple Music ADI libraries. Since
November 2026 Apple's GrandSlam service rejects that data:

| Symptom | Cause |
|---|---|
| `finishMachineProvisioning` answers `-29003 "This action could not be completed due to possible environment mismatch."` | Provisioning data produced by the Android ADI libraries is refused. Every Apple Music library version from December 2023 to January 2026 was tested from the server itself and all failed, while the same requests through Mac-based servers succeeded. |
| Sign-in fails when `X-MMe-Client-Info` contains `macOS;` | GrandSlam only accepts the older `Mac OS X;` form ([SideStore#1745](https://github.com/SideStore/SideStore/issues/1745)). |
| `GET /` returns `500` | The server never manages to provision its own V1 machine. |

Self-hosting the original image cannot fix this. Only servers that emulate the
**macOS** ADI keep working, so this fork switches to one.

## How it works

```mermaid
flowchart LR
    C["Client<br/>SideStore · AltServer · GetMoreRam"] -- "HTTPS / WebSocket" --> P["proxy/proxy.py<br/>public port 6969"]
    P -- "127.0.0.1:7000" --> R["anisette-server-rs --backend macos<br/>Apple adid (macOS 26.7.1) under Unicorn"]
    C -- "start / finish provisioning" --> A[("Apple GrandSlam<br/>gsa.apple.com")]
    R -- "V1 machine provisioning" --> A
```

The container runs two processes, started by `proxy/start.sh`:

1. **[anisette-server-rs](https://github.com/fdkevin0/anisette-server-rs)** with its
   macOS backend, on `127.0.0.1:7000`. Its Docker image bundles Apple's `adid`
   binary (macOS 26.7.1, build 25G241), verified with SHA-256 when the image is
   built. It is supervised and restarted whenever it exits.
2. **`proxy/proxy.py`** (Python, aiohttp) on the public port. It:
   - advertises the `Mac OS X` identity GrandSlam accepts for sign-in;
   - adds `X-Apple-I-MD-RINFO` to the V3 finish-provisioning message, because the
     macOS backend requires it and standard V3 clients never send it;
   - returns the same RINFO, time zone and content type as ani.jkcoxson.com;
   - runs emulator-bound requests one at a time (see [Free plan limits](#free-plan-limits));
   - pings its own public URL every 10 minutes on Render so the free instance
     does not go to sleep;
   - passes every other request through unchanged.

The proxy starts only after the ADI server is listening. That keeps startup
provisioning from competing for CPU.

## Using it

Set the Anisette server URL in your client to:

```
https://iamgasgass-anisette.onrender.com
```

- **SideStore / GetMoreRam / other V3 clients:** leave *Customize Client Info*
  and *Customize User-Agent* **off** so the client uses the identity the server
  provides. If you switch from another server, sign out, reset the Anisette data
  (`adi.pb`) if the client offers it, and sign in again.
- **V1 clients (AltServer-Linux and similar):** use the same URL. `GET /` returns
  a complete header set.

## API

| Method | Path | Description |
|---|---|---|
| `GET` | `/` | V1: complete Anisette header set for the server's own provisioned machine |
| `GET`, `HEAD` | `/v3/client_info` | `client_info` and `user_agent` the client must use with Apple |
| `GET` (WebSocket) | `/v3/provisioning_session` | V3 provisioning: `GiveIdentifier` → `identifier` → `GiveStartProvisioningData` → `spim` → `GiveEndProvisioningData` (`cpim`) → `ptm` + `tk` → `ProvisioningSuccess` (`adi_pb`) |
| `POST` | `/v3/get_headers` | V3: `{"identifier", "adi_pb"}` → `X-Apple-I-MD`, `X-Apple-I-MD-M`, `X-Apple-I-MD-RINFO` |

Example:

```console
$ curl -s https://iamgasgass-anisette.onrender.com/v3/client_info
{"client_info":"<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>","user_agent":"akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0"}
```

## Compatibility with ani.jkcoxson.com

Responses were compared field by field against ani.jkcoxson.com:

| Field | Value | Same as ani.jkcoxson.com |
|---|---|---|
| `X-MMe-Client-Info` / `client_info` | `<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>` | ✅ |
| `user_agent` | `akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0` | ✅ |
| `X-Apple-I-MD-RINFO` on `GET /` | `33883392` | ✅ |
| `X-Apple-I-MD-RINFO` on `/v3/get_headers` | `17106176` | ✅ |
| `X-Apple-I-TimeZone`, `X-Apple-Locale`, `X-Apple-I-SRL-NO` | `GMT`, `en_US`, `0` | ✅ |
| `Content-Type`, JSON key order | `application/json`, alphabetical | ✅ |
| `X-Apple-I-Client-Time`, `X-Apple-I-MD` | current time, one-time password | always differ |
| `X-Apple-I-MD-M`, `X-Apple-I-MD-LU`, `X-Mme-Device-Id` | this server's machine | differ by design |

The last row identifies the machine registered with Apple. Rewriting those values
would break Apple's consistency checks, so they are left as the ADI server
generates them.

## Deploy on Render

[Render](https://render.com) can host this server for free. Its free tier is
enough for personal use. Render may ask for a card to verify your account, but
the free instance costs nothing.

You need your own copy (fork) of this repository, because Render builds the
server from it:

1. Sign up on [GitHub](https://github.com/signup) if you don't have an account.
2. Open [iamgasgass/anisette-v3-server](https://github.com/iamgasgass/anisette-v3-server).
3. Click **Fork**, then **Create fork**.
4. In your fork, open the green **Code** menu and copy the `.git` URL:
   ```
   https://github.com/[your-github-username]/anisette-v3-server.git
   ```
   - Keep it for the next steps.

Then create the service on Render:

1. Sign up on [Render](https://dashboard.render.com/register).
2. Click **New +** → **Web Service**.
3. Open the **Public Git Repository** tab, paste the `.git` URL from above and
   click **Connect**.
4. Fill in the form:

   | Field | Value |
   |---|---|
   | Name | any name, for example `my-anisette`. It becomes part of your URL. |
   | Region | the one closest to you |
   | Branch | `main` |
   | Root Directory | leave blank |
   | Language / Environment | `Docker` |
   | Instance Type | `Free` |
   | Environment Variables | `PORT` = `6969` |

   Then click **Deploy Web Service**.
5. Wait for the build to finish (a few minutes). The log ends like this:
   ```
   Listening on 127.0.0.1:7000; default backend=macos; override per request with ?backend=android|macos|windows
   anisette-server is up, starting proxy on port 6969
   ==> Your service is live 🎉
   ```
   *Before that you may see `execution budget exhausted` and
   `anisette-server exited … restarting`. That's normal on the free instance:
   the server retries until it has provisioned its machine. If the deploy
   fails, or to update your server after syncing your fork, open **Manual
   Deploy** → **Deploy latest commit**. A service created from a public Git
   URL doesn't redeploy on its own when the fork changes.*
6. Your server's address is the link at the top of the service page:
   ```
   https://[your-server-name].onrender.com
   ```

> [!TIP]
> The **Deploy to Render** button at the top of this page creates the same
> service from `render.yaml` in one click, without a fork. The fork route above
> lets you choose when your server picks up changes.

## Run with Docker

On any Linux host (`linux/amd64` or `linux/arm64`):

```bash
docker build -t anisette-macos .
docker run -d --restart unless-stopped --name anisette -p 6969:6969 anisette-macos
curl -s http://localhost:6969/
```

The image is built on `ghcr.io/fdkevin0/anisette-server-rs`. For public use,
put a TLS reverse proxy in front of it.

## Configuration

Every setting is optional and is read from environment variables.

| Variable | Default | Description |
|---|---|---|
| `PORT` | `6969` | Public port of the proxy |
| `ANISETTE_CLIENT_INFO` | `<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>` | Advertised client identity |
| `ANISETTE_USER_AGENT` | `akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0` | Advertised user agent |
| `ANISETTE_V1_RINFO` | `33883392` | RINFO on `GET /` (empty = value from the ADI server) |
| `ANISETTE_V1_TIMEZONE` | `GMT` | Time zone on `GET /` (empty = value from the ADI server) |
| `ANISETTE_HEADERS_RINFO` | `17106176` | RINFO on `/v3/get_headers` (empty = value from the ADI server) |
| `ANISETTE_RINFO` | `67437824` | Fallback RINFO injected into V3 provisioning. The proxy normally learns the real value from the ADI server. |
| `ANISETTE_UPSTREAM` | `http://127.0.0.1:7000` | Address of the ADI server |
| `KEEPALIVE` | `1` | `1` = ping `RENDER_EXTERNAL_URL` so the free instance stays awake; `0` = off |
| `KEEPALIVE_SECONDS` | `600` | Keep-alive interval |
| `SELFTEST` | `0` | `1` = run a full V3 provisioning test against Apple 30 s after startup and log it with the prefix `SELFTEST` |

> [!WARNING]
> Values that do not match what GrandSlam expects break sign-in. For example, the
> client info `<MacBookPro16,2> <Mac OS X;26.7.1;25G241> …` failed sign-in with
> `-22410`, and a different RINFO in `get_headers` made Developer Services fail. Change these values only to
> follow a known Apple-side change.

## Free plan limits

- **CPU:** the free instance has about 0.1 CPU, and the emulator gives each
  native ADI call a fixed 5-second budget. A provisioning step takes roughly
  4 to 5 seconds, so the proxy runs emulator-bound work one request at a time.
  Under heavy concurrent load clients may wait a few seconds.
- **Sleep:** Render suspends free services after 15 minutes without traffic.
  The built-in keep-alive prevents that. A single always-on service fits in
  Render's 750 free instance hours per month.
- **No persistent disk:** after a restart or deploy, the server provisions a new
  machine, so `X-Mme-Device-Id`, `X-Apple-I-MD-M` and `X-Apple-I-MD-LU` change.
  Clients that use V3 keep their own `adi.pb` and are not affected.

## Troubleshooting

| Message | Meaning and fix |
|---|---|
| `503 {"result":"Error","message":"anisette backend is starting…"}` | The ADI server is still starting or provisioning. Retry after a few seconds. |
| `EndProvisioningError … end provisioning failed` | An emulator call ran out of its 5-second budget. Retry. Concurrent requests are serialized to make this rare. |
| `-22410 This action could not be completed` at sign-in | The client is using a client info GrandSlam refuses. Turn off client info and user agent overrides in the client and sign in again. |
| `Bad server response` / `unexpected response format` from Developer Services | Headers that don't match the expected identity or RINFO. Use the defaults above, sign out, and sign in again. |
| `Failed to get anisette headers … state restoration or OTP generation failed` | The client sent an `adi_pb` made by another server. The server now answers `not provisioned for this server (-45061); reprovision required`, like ani.jkcoxson.com, and clients re-provision automatically. |
| `-29003 possible environment mismatch` | The client is talking to an Android-based Anisette server. Point it at this server. |

The logs (on Render: *Logs*) show every V3 session with the field names
exchanged, never the data, and every `get_headers` result:

```
[v3 6c38fc1c] client -> {"spim": "<464 chars>"}
[v3 6c38fc1c] server -> {"cpim": "<368 chars>", "result": "GiveEndProvisioningData"}
[http] get_headers OK (RINFO 17106176)
```

## Repository layout

| Path | Purpose |
|---|---|
| `Dockerfile` | Image based on `ghcr.io/fdkevin0/anisette-server-rs`, with Python and the proxy added |
| `render.yaml` | Render blueprint for the free web service |
| `.github/workflows/build.yml` | CI: builds the image, starts it and checks `/v3/client_info` (the **Build anisette** badge) |
| `proxy/proxy.py` | Compatibility proxy |
| `proxy/start.sh` | Starts the ADI server, waits for it, then starts the proxy and the optional self-test |
| `proxy/selftest.py` | End-to-end V3 provisioning test against Apple |
| `proxy/apple-root-ca.pem` | Apple Root CA, SHA-256 `B0:B1:73:0E:…:10:01:F0:24`. Used only by the self-test to verify `gsa.apple.com`. |
| `source/`, `dub.json`, `dub.selections.json`, `setup-anisette-v3-ansible.yaml` | The original D server and its Ansible playbook, kept for reference. They are no longer built because their Android ADI data is refused by Apple. |

## Credits

- [Dadoum/anisette-v3-server](https://github.com/Dadoum/anisette-v3-server) and
  [Dadoum/Provision](https://github.com/Dadoum/Provision): the original server
  and the Anisette V3 protocol work this fork started from.
- [fdkevin0/anisette-server-rs](https://github.com/fdkevin0/anisette-server-rs):
  the macOS ADI emulation this fork runs.
- [ani.jkcoxson.com](https://ani.jkcoxson.com): the reference implementation for
  response compatibility.

This project is not affiliated with Apple. Apple binaries are not stored in this
repository. They come from the upstream `anisette-server-rs` image.
