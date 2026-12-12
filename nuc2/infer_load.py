#!/usr/bin/env python3
"""Inference load generator for OVMS (KServe v2 REST, binary tensor extension). stdlib only.

  infer_load.py http://HOST:8000 mobilenet,yolov5su --seconds 600 --threads 4
"""
import argparse, json, os, struct, sys, threading, time, urllib.request


def meta(base, model):
    with urllib.request.urlopen(f"{base}/v2/models/{model}", timeout=30) as r:
        m = json.load(r)
    i = m["inputs"][0]
    shape = [1 if int(d) < 1 else int(d) for d in i["shape"]]
    return i["name"], shape, i["datatype"]


def build(name, shape, dtype):
    n = 1
    for d in shape:
        n *= d
    if dtype != "FP32":
        raise SystemExit(f"unsupported datatype {dtype}")
    raw = struct.pack(f"<{n}f", *([0.5] * n))
    hdr = json.dumps({"inputs": [{"name": name, "shape": shape, "datatype": dtype,
                                  "parameters": {"binary_data_size": len(raw)}}]}).encode()
    return hdr + raw, len(hdr)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("base"); ap.add_argument("models")
    ap.add_argument("--seconds", type=int, default=60)
    ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--report", type=int, default=30)
    a = ap.parse_args()
    reqs = {}
    for m in a.models.split(","):
        name, shape, dtype = meta(a.base, m)
        body, hl = build(name, shape, dtype)
        reqs[m] = (body, hl)
        print(f"model {m}: input {name} {shape} {dtype}, body {len(body)/1e6:.2f} MB", flush=True)
    lock = threading.Lock()
    stats = {m: {"ok": 0, "err": 0, "lat": []} for m in reqs}
    last_err = [""]
    stop = time.time() + a.seconds

    def worker(k):
        models = list(reqs)
        i = k
        while time.time() < stop:
            m = models[i % len(models)]; i += 1
            body, hl = reqs[m]
            t = time.time()
            try:
                rq = urllib.request.Request(f"{a.base}/v2/models/{m}/infer", data=body, method="POST",
                                            headers={"Inference-Header-Content-Length": str(hl),
                                                     "Content-Type": "application/octet-stream"})
                with urllib.request.urlopen(rq, timeout=60) as r:
                    r.read()
                dt = time.time() - t
                with lock:
                    stats[m]["ok"] += 1; stats[m]["lat"].append(dt)
            except Exception as e:  # noqa
                with lock:
                    stats[m]["err"] += 1; last_err[0] = f"{type(e).__name__}: {e}"
                time.sleep(1)

    ths = [threading.Thread(target=worker, args=(k,), daemon=True) for k in range(a.threads)]
    t0 = time.time()
    [t.start() for t in ths]
    prev = {m: 0 for m in reqs}
    while time.time() < stop:
        time.sleep(min(a.report, max(0.5, stop - time.time())))
        with lock:
            line = []
            for m, s in stats.items():
                d = s["ok"] - prev[m]; prev[m] = s["ok"]
                lat = sorted(s["lat"][-d:]) if d else []
                p50 = lat[len(lat) // 2] * 1000 if lat else 0
                p99 = lat[int(len(lat) * .99)] * 1000 if lat else 0
                line.append(f"{m}: +{d} ok, err={s['err']}, p50={p50:.0f}ms p99={p99:.0f}ms")
        print(f"[{time.time()-t0:6.0f}s] " + " | ".join(line), flush=True)
    [t.join(5) for t in ths]
    el = time.time() - t0
    print("--- summary")
    for m, s in stats.items():
        lat = sorted(s["lat"])
        if lat:
            print(f"{m}: ok={s['ok']} err={s['err']} rate={s['ok']/el:.1f}/s "
                  f"p50={lat[len(lat)//2]*1000:.0f}ms p95={lat[int(len(lat)*.95)]*1000:.0f}ms "
                  f"p99={lat[int(len(lat)*.99)]*1000:.0f}ms max={lat[-1]*1000:.0f}ms")
        else:
            print(f"{m}: ok=0 err={s['err']}")
    if last_err[0]:
        print("last error:", last_err[0])


if __name__ == "__main__":
    main()
