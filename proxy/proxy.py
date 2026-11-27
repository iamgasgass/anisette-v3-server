"""Front proxy for anisette-server-rs (macOS ADI backend).

* Advertises the "Mac OS X" client identity that GrandSlam still accepts
  for sign-in (it rejects "macOS;" client info since 2026-11-20).
* Adds the X-Apple-I-MD-RINFO field to the V3 finish-provisioning message,
  which the macOS backend requires but standard V3 clients (SideStore,
  AltServer, omnisette) do not send.
* Passes every other request through unchanged.
"""
import asyncio
import json
import os
import uuid

import aiohttp
from aiohttp import WSMsgType, web

UPSTREAM = os.environ.get("ANISETTE_UPSTREAM", "http://127.0.0.1:7000")
CLIENT_INFO = os.environ.get(
    "ANISETTE_CLIENT_INFO",
    "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
)
USER_AGENT = os.environ.get("ANISETTE_USER_AGENT", "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0")
# Fallback only: the RINFO GrandSlam gave the server's own macOS machine is
# learned from the upstream V1 response and used instead when available.
RINFO = os.environ.get("ANISETTE_RINFO", "67437824")
learned_rinfo = None
# RINFO returned to clients by /v3/get_headers (ani.jkcoxson.com returns 17106176).
HEADERS_RINFO = os.environ.get("ANISETTE_HEADERS_RINFO", "17106176")
# V1 (GET /) values as served by ani.jkcoxson.com; empty to keep the upstream value.
V1_RINFO = os.environ.get("ANISETTE_V1_RINFO", "33883392")
V1_TIMEZONE = os.environ.get("ANISETTE_V1_TIMEZONE", "GMT")

# The emulator gives each native ADI call a 5 s budget and the free instance
# has ~0.1 CPU: run calls that hit the emulator one at a time.
emulator = asyncio.Lock()
COMMON = {"Cache-Control": "no-store", "Implementation-Version": "anisette-server-rs 0.2.1 (macos, Mac OS X front)"}


def reply(data, status=200):
    resp = web.Response(status=status, body=json.dumps(data, separators=(",", ":")).encode(), headers=COMMON)
    resp.headers["Content-Type"] = "application/json"
    return resp


def remember_rinfo(data):
    global learned_rinfo
    value = str(data.get("X-Apple-I-MD-RINFO", ""))
    if value.isdigit() and int(value) > 0:
        learned_rinfo = value


async def current_rinfo(session):
    if learned_rinfo is None:
        try:
            async with session.get(UPSTREAM + "/") as r:
                if r.status == 200:
                    remember_rinfo(json.loads(await r.read()))
        except (aiohttp.ClientError, ValueError):
            pass
    return learned_rinfo or RINFO


async def v1(request):
    async with emulator:
        async with request.app["session"].get(UPSTREAM + "/", params=request.query) as r:
            body = await r.read()
            status, ctype = r.status, r.content_type
    if status != 200:
        return web.Response(status=status, body=body, content_type=ctype, headers=COMMON)
    data = json.loads(body)
    remember_rinfo(data)
    data.pop("User-Agent", None)
    data["X-MMe-Client-Info"] = CLIENT_INFO
    if V1_RINFO:
        data["X-Apple-I-MD-RINFO"] = V1_RINFO
    if V1_TIMEZONE:
        data["X-Apple-I-TimeZone"] = V1_TIMEZONE
    return reply(dict(sorted(data.items())))


async def client_info(request):
    return reply({"client_info": CLIENT_INFO, "user_agent": USER_AGENT})


def describe(text):
    """Log-safe summary of a provisioning message: keys, short values, sizes of blobs."""
    try:
        payload = json.loads(text)
    except ValueError:
        return f"<non-json {len(text)} chars>"
    if not isinstance(payload, dict):
        return f"<json {type(payload).__name__}>"
    out = {}
    for k, v in payload.items():
        if isinstance(v, str) and len(v) > 40:
            out[k] = f"<{len(v)} chars>"
        else:
            out[k] = v
    return json.dumps(out)


async def provisioning_session(request):
    sid = uuid.uuid4().hex[:8]
    print(f"[v3 {sid}] session from {request.headers.get('X-Forwarded-For', request.remote)} "
          f"UA={request.headers.get('User-Agent', '')!r}", flush=True)
    client = web.WebSocketResponse(max_msg_size=8 << 20)
    await client.prepare(request)
    url = UPSTREAM.replace("http", "ws", 1) + "/v3/provisioning_session"
    held = False

    async def release():
        nonlocal held
        if held:
            held = False
            emulator.release()

    async with request.app["session"].ws_connect(url, params=request.query, max_msg_size=8 << 20) as upstream:

        async def client_to_upstream():
            nonlocal held
            async for msg in client:
                if msg.type == WSMsgType.TEXT:
                    text = msg.data
                    try:
                        payload = json.loads(text)
                        if "ptm" in payload and "tk" in payload and "X-Apple-I-MD-RINFO" not in payload:
                            payload["X-Apple-I-MD-RINFO"] = await current_rinfo(request.app["session"])
                            text = json.dumps(payload)
                    except ValueError:
                        pass
                    print(f"[v3 {sid}] client -> {describe(text)}", flush=True)
                    if not held and ('"spim"' in text or '"ptm"' in text):
                        await emulator.acquire()
                        held = True
                    await upstream.send_str(text)
                elif msg.type == WSMsgType.BINARY:
                    await upstream.send_bytes(msg.data)
                else:
                    break
            await upstream.close()

        async def upstream_to_client():
            async for msg in upstream:
                if msg.type == WSMsgType.TEXT:
                    print(f"[v3 {sid}] server -> {describe(msg.data)}", flush=True)
                    await release()
                    await client.send_str(msg.data)
                elif msg.type == WSMsgType.BINARY:
                    await client.send_bytes(msg.data)
                else:
                    break
            await client.close()

        try:
            results = await asyncio.gather(client_to_upstream(), upstream_to_client(), return_exceptions=True)
        finally:
            await release()
    for r in results:
        if isinstance(r, Exception):
            print(f"[v3 {sid}] relay error: {r!r}", flush=True)
    print(f"[v3 {sid}] closed", flush=True)
    return client


async def get_headers(request):
    body = await request.read()
    async with emulator:
        async with request.app["session"].post(UPSTREAM + "/v3/get_headers", params=request.query, data=body,
                                               headers={"Content-Type": "application/json"}) as r:
            data = await r.read()
    try:
        payload = json.loads(data)
    except ValueError:
        payload = None
    if isinstance(payload, dict) and payload.get("result") == "Headers":
        if HEADERS_RINFO:
            payload["X-Apple-I-MD-RINFO"] = HEADERS_RINFO
        print(f"[http] get_headers OK (RINFO {payload.get('X-Apple-I-MD-RINFO')})", flush=True)
        return reply(payload)
    if isinstance(payload, dict) and payload.get("result") == "GetHeadersError":
        # The stored adi_pb cannot be used here (made by another server, or by an
        # older state). Answer like ani.jkcoxson.com: clients such as isideload and
        # SideStore look for -45061 (ADI "not provisioned") and re-provision.
        message = str(payload.get("message", ""))
        if "-45061" not in message:
            payload["message"] = f"not provisioned for this server (-45061); reprovision required: {message}"
        print(f"[http] get_headers -> reprovision required ({message})", flush=True)
        return reply({"message": payload["message"], "result": "GetHeadersError"})
    print(f"[http] get_headers -> {r.status} {data[:300]!r}", flush=True)
    resp = web.Response(status=r.status, body=data, headers=COMMON)
    resp.headers["Content-Type"] = "application/json"
    return resp


async def passthrough(request):
    body = await request.read()
    print(f"[http] {request.method} {request.path_qs} ({len(body)} bytes)", flush=True)
    headers = {k: v for k, v in request.headers.items() if k.lower() in ("content-type", "accept")}
    async with request.app["session"].request(request.method, UPSTREAM + request.path, params=request.query,
                                              data=body, headers=headers) as r:
        data = await r.read()
        if r.status != 200 or b"Error" in data[:200]:
            print(f"[http] {request.path} -> {r.status} {data[:300]!r}", flush=True)
        return web.Response(status=r.status, body=data, content_type=r.content_type, headers=COMMON)


@web.middleware
async def upstream_unavailable(request, handler):
    try:
        return await handler(request)
    except aiohttp.ClientConnectionError:
        return reply({"result": "Error", "message": "anisette backend is starting, retry in a few seconds"}, status=503)


async def keepalive(app):
    """Render's free plan sleeps after 15 idle minutes; ping our public URL (through
    Render's router, so it counts as traffic) on an endpoint that skips the emulator."""
    url = os.environ.get("RENDER_EXTERNAL_URL", "").rstrip("/")
    if not url or os.environ.get("KEEPALIVE", "1") != "1":
        return
    interval = int(os.environ.get("KEEPALIVE_SECONDS", "600"))
    while True:
        await asyncio.sleep(interval)
        try:
            async with app["session"].get(url + "/v3/client_info") as r:
                await r.read()
        except (aiohttp.ClientError, asyncio.TimeoutError) as e:
            print(f"[keepalive] {e!r}", flush=True)


async def on_startup(app):
    app["session"] = aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=120))
    app["keepalive"] = asyncio.create_task(keepalive(app))


async def on_cleanup(app):
    app["keepalive"].cancel()
    await app["session"].close()


app = web.Application(client_max_size=8 << 20, middlewares=[upstream_unavailable])
app.on_startup.append(on_startup)
app.on_cleanup.append(on_cleanup)
app.router.add_get("/", v1)
app.router.add_get("/v3/client_info", client_info)
app.router.add_get("/v3/provisioning_session", provisioning_session)
app.router.add_post("/v3/get_headers", get_headers)
app.router.add_route("*", "/{tail:.*}", passthrough)

if __name__ == "__main__":
    web.run_app(app, host="0.0.0.0", port=int(os.environ.get("PORT", "6969")), access_log=None)
