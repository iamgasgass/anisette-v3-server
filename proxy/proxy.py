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
COMMON = {"Cache-Control": "no-store", "Implementation-Version": "anisette-server-rs 0.2.1 (macos, Mac OS X front)"}


def reply(data, status=200):
    return web.Response(status=status, text=json.dumps(data, separators=(",", ":")),
                        content_type="application/json", headers=COMMON)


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
    async with request.app["session"].get(UPSTREAM + "/", params=request.query) as r:
        body = await r.read()
        if r.status != 200:
            return web.Response(status=r.status, body=body, content_type=r.content_type, headers=COMMON)
    data = json.loads(body)
    remember_rinfo(data)
    data.pop("User-Agent", None)
    data["X-MMe-Client-Info"] = CLIENT_INFO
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
    async with request.app["session"].ws_connect(url, params=request.query, max_msg_size=8 << 20) as upstream:

        async def client_to_upstream():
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
                    await client.send_str(msg.data)
                elif msg.type == WSMsgType.BINARY:
                    await client.send_bytes(msg.data)
                else:
                    break
            await client.close()

        results = await asyncio.gather(client_to_upstream(), upstream_to_client(), return_exceptions=True)
    for r in results:
        if isinstance(r, Exception):
            print(f"[v3 {sid}] relay error: {r!r}", flush=True)
    print(f"[v3 {sid}] closed", flush=True)
    return client


async def get_headers(request):
    body = await request.read()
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
        return reply(payload, status=r.status)
    print(f"[http] get_headers -> {r.status} {data[:300]!r}", flush=True)
    return web.Response(status=r.status, body=data, content_type="application/json", headers=COMMON)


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


async def on_startup(app):
    app["session"] = aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=120))


async def on_cleanup(app):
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
