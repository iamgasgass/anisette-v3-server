import asyncio, base64, json, os, plistlib, sys, uuid, datetime, requests, websockets, ssl
srv = sys.argv[1]; scheme = sys.argv[2] if len(sys.argv) > 2 else "https"
CA = "/opt/proxy/ca-with-apple.pem"
s = requests.Session(); s.verify = CA
ci = s.get(f"{scheme}://{srv}/v3/client_info", timeout=90).json(); print("client_info", ci)
ident = os.urandom(16); idb64 = base64.b64encode(ident).decode()
import hashlib
lu = hashlib.sha256(ident).hexdigest().upper()
dev = str(uuid.uuid4()).upper()
def hdr():
    return {"User-Agent": ci["user_agent"], "X-Mme-Client-Info": ci["client_info"], "X-Mme-Device-Id": dev,
            "X-Apple-I-MD-LU": lu, "X-Apple-I-Client-Time": datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"),
            "X-Apple-I-TimeZone": "UTC", "X-Apple-Locale": "en_US", "X-Apple-Legacy": "1", "X-Apple-I-SRL-NO": "0",
            "Content-Type": "text/x-xml-plist", "Accept": "*/*"}
bag = plistlib.loads(s.get("https://gsa.apple.com/grandslam/GsService2/lookup", headers=hdr(), timeout=30).content)["urls"]
def post(url, req):
    r = s.post(url, headers=hdr(), data=plistlib.dumps({"Header": {}, "Request": req}), timeout=30)
    print("  apple", url, r.status_code, r.text.replace("\n"," ")[:700] if r.status_code != 200 else "")
    try: return plistlib.loads(r.content)["Response"]
    except Exception: print(r.text[:500]); raise
async def main():
    ctx = ssl.create_default_context(cafile=CA)
    async with websockets.connect((("wss" if scheme=="https" else "ws") + f"://{srv}/v3/provisioning_session"), ssl=(ctx if scheme=="https" else None), open_timeout=90) as ws:
        while True:
            m = json.loads(await ws.recv()); print("srv>", {k:(v[:40] if isinstance(v,str) else v) for k,v in m.items()})
            r = m.get("result")
            if r == "GiveIdentifier": await ws.send(json.dumps({"identifier": idb64}))
            elif r == "GiveStartProvisioningData":
                resp = post(bag["midStartProvisioning"], {}); print("  start:", {k:str(v)[:60] for k,v in resp.items()})
                await ws.send(json.dumps({"spim": resp["spim"]}))
            elif r == "GiveEndProvisioningData":
                resp = post(bag["midFinishProvisioning"], {"cpim": m["cpim"]}); print("  finish:", {k:str(v)[:80] for k,v in resp.items()})
                await ws.send(json.dumps({"ptm": resp["ptm"], "tk": resp["tk"]}))
            elif r == "ProvisioningSuccess":
                h = s.post(f"{scheme}://{srv}/v3/get_headers", json={"identifier": idb64, "adi_pb": m["adi_pb"]}, timeout=60).json()
                print("HEADERS:", h); return
            else: return
asyncio.run(main())
