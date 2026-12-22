"""Does a new process get the USB3 Vision camera after the old one ended (or did not end)?

Runs in a camgrab container (arv_infer.py in C:\\app). Every scenario starts an "old" process that
streams, ends it in a certain way, and at once starts a "new" process that retries until it has a frame.

  restart_test.py [rounds=5] [scenario,...]
Scenarios:
  close      old closes stream and camera, then exits
  exit       old returns from main while its grab thread is streaming (no close)
  _exit      os._exit while streaming
  kill       TerminateProcess while streaming (what a forced container stop does)
  hung       old stays alive and keeps the camera (never reacts to the stop request)
  hung-idle  as hung, but the old process has stopped acquisition and only keeps the camera object
"""
import os
import subprocess
import sys
import threading
import time

sys.path.insert(0, r"C:\app")
os.environ.setdefault("CAM_PROTOCOL", "usb3")
ME = os.path.abspath(sys.argv[0])


def camera():
    import arv_infer as a
    libs = getattr(camera, "libs", None) or a.load_aravis()
    camera.libs = libs
    return a.Camera(*libs, "")


def old(mode):
    cam = camera()
    run = {"on": True, "frames": 0}

    def grab():
        while run["on"]:
            img, ok = cam.pop(1.0)
            run["frames"] += img is not None
            if run["frames"] == 3 and not run.get("said"):
                run["said"] = True
                print("READY", flush=True)

    th = threading.Thread(target=grab, daemon=True)
    th.start()
    sys.stdin.readline()                       # the stop request
    if mode == "close":
        run["on"] = False
        th.join()
        cam.close()
    elif mode == "_exit":
        os._exit(0)
    elif mode == "hung":
        time.sleep(3600)
    elif mode == "hung-idle":
        run["on"] = False
        th.join()
        cam._call(cam.arv.arv_camera_stop_acquisition, cam.cam)
        print("IDLE", flush=True)
        time.sleep(3600)
    # exit / close: fall off the end of main


def new(limit):
    t0, fails, first = time.time(), 0, ""
    while time.time() - t0 < limit:
        try:
            cam = camera()
            for _ in range(5):
                img, ok = cam.pop(2.0)
                if img is not None:
                    break
            cam.close()
            if img is not None:
                print("OK %.1f s, %d failed attempts %s" % (time.time() - t0, fails, first), flush=True)
                return
            raise RuntimeError("opened but no frame in 10 s")
        except Exception as e:
            fails += 1
            first = first or "(first: %s)" % str(e)[:110]
            time.sleep(0.5)
    print("FAILED for %.0f s, %d attempts %s" % (time.time() - t0, fails, first), flush=True)


def child(*args):
    return subprocess.Popen([sys.executable, "-u", ME, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)


def wait_for(p, word, limit=40):
    got = []
    t = threading.Timer(limit, p.kill)
    t.start()
    for line in p.stdout:
        got.append(line.strip())
        if word in line:
            t.cancel()
            return True
    t.cancel()
    print("   old did not get READY:", got[-3:])
    return False


def main():
    rounds = int(sys.argv[1]) if len(sys.argv) > 1 else 5
    names = sys.argv[2].split(",") if len(sys.argv) > 2 else ["close", "exit", "_exit", "kill", "hung", "hung-idle"]
    for s in names:
        n = 1 if s.startswith("hung") else rounds
        for r in range(n):
            o = child("old", s)
            if not wait_for(o, "READY"):
                continue
            t0 = time.time()
            if s == "kill":
                o.kill()
            else:
                o.stdin.write("stop\n")
                o.stdin.flush()
            if s == "hung-idle":
                wait_for(o, "IDLE")
            gone = "alive"
            if not s.startswith("hung"):
                try:
                    o.wait(20)
                    gone = "gone after %.2f s, code %s" % (time.time() - t0, o.returncode)
                except subprocess.TimeoutExpired:
                    gone = "STILL ALIVE after 20 s"
            q = child("new", "8" if s.startswith("hung") else "30")
            print("%-10s old %-34s new: %s" % (s, gone, q.communicate()[0].strip().splitlines()[-1]), flush=True)
            if o.poll() is None:
                o.kill()
                t1 = time.time()
                o.wait()
                q = child("new", "30")
                print("%-10s   old killed (%.2f s)               new: %s" % (
                    "", time.time() - t1, q.communicate()[0].strip().splitlines()[-1]), flush=True)


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "old":
        old(sys.argv[2])
    elif len(sys.argv) > 1 and sys.argv[1] == "new":
        new(float(sys.argv[2]))
    else:
        main()
