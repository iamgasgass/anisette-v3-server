# Diagnostic: find an Apple Music APK version whose ADI libraries GrandSlam still accepts.
import hashlib, io, os, subprocess, sys, time, zipfile, requests
CDX = "https://web.archive.org/cdx/search/cdx"
URL = "apps.mzstatic.com/content/android-apple-music-apk/applemusic.apk"
LIBS = ["libCoreADI.so", "libstoreservicescore.so"]
def log(*a): print("LIBTEST", *a, flush=True)
cur = os.path.expanduser("~/.config/anisette-v3/lib")
for l in LIBS:
    p = os.path.join(cur, l)
    if os.path.exists(p): log("current", l, hashlib.sha256(open(p, "rb").read()).hexdigest()[:16], os.path.getsize(p))
try:
    rows = requests.get(CDX, params={"url": URL, "output": "json", "fl": "timestamp,digest,length,statuscode", "collapse": "digest"}, timeout=60).json()[1:]
except Exception as e:
    log("cdx failed", e); sys.exit()
rows = [r for r in rows if r[3] == "200" and r[0] < "20260101"]
log("snapshots", [(r[0], r[2]) for r in rows])
port = 7100
for ts, digest, length, _ in reversed(rows):  # newest first
    port += 1
    d = f"/tmp/apk_{ts}"
    try:
        log(ts, "downloading")
        with requests.get(f"https://web.archive.org/web/{ts}id_/https://{URL}", timeout=300, stream=True) as resp:
            with open("/tmp/apk.zip", "wb") as f:
                for chunk in resp.iter_content(1 << 20): f.write(chunk)
        z = zipfile.ZipFile("/tmp/apk.zip")
        os.makedirs(d + "/lib", exist_ok=True)
        for l in LIBS:
            open(f"{d}/lib/{l}", "wb").write(z.read(f"lib/x86_64/{l}"))
        del z
        h = hashlib.sha256(open(f"{d}/lib/libstoreservicescore.so", "rb").read()).hexdigest()[:16]
    except Exception as e:
        log(ts, "download/extract failed", e); continue
    srv = subprocess.Popen(["/opt/anisette-v3-server", "--adi-path", d, "-p", str(port), "-n", "127.0.0.1", "--timeout", "30000"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(8)
    r = subprocess.run([sys.executable, "/opt/diag/v3test.py", f"127.0.0.1:{port}", "http"], capture_output=True, text=True, timeout=180)
    out = r.stdout + r.stderr
    ok = "HEADERS:" in out
    ec = [x for x in out.splitlines() if "finish:" in x]
    log(ts, "sss", h, "RESULT", "OK" if ok else "FAIL", ec[0][:160] if ec else out[-300:].replace("\n", " "))
    srv.kill(); srv.wait()
    if ok:
        log("WORKING_SNAPSHOT", ts)
        break
log("done")
