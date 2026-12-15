"""Aravis -> OVMS bridge for the edge lab.

Grabs frames from a GigE Vision or USB3 Vision camera with Aravis (libaravis-0.8 through ctypes, so the
same file runs on Windows and Linux), resizes each frame to the model input and sends it to
an OpenVINO Model Server over the KServe v2 REST API (binary tensors).

Environment:
  OVMS_URL       http://host:8000                     (required)
  MODELS         comma list, default "mobilenet,yolov5su"
  CAM_ADDR       camera IP or Aravis device id; empty = first camera found by discovery
  CAM_PROTOCOL   any (default), gige or usb3: which cameras discovery may pick
  CAM_SERIAL     pick the camera with this serial number
  CAM_PIXEL_FORMAT  set the camera's PixelFormat (e.g. Mono8, BayerRG8, RGB8); default: leave it
  CAM_USB_MODE   USB3 Vision transfer mode: async (Aravis default) or sync
  CAM_FAKE       1 = enable Aravis' built-in fake camera (tests the non-GigE code path without hardware)
  CAM_FPS        requested AcquisitionFrameRate (default: leave the camera's value)
  CAM_PACKET     GigE only: GVSP packet size, default 1400 (fits a 1500 MTU without negotiation)
  CAM_SOCKET_BUFFER  GigE only: UDP receive buffer in bytes, default 16 MiB
  REPORT         seconds between report lines, default 30
  CAM_IDLE_TIMEOUT  seconds without a frame before the camera is reopened, default 10
                 (set it well above the frame interval for slow cameras)
  CAM_EXIT_AFTER  seconds without a usable camera before the process exits with code 3, default 0 =
                 never. In a Windows container a device that is (re)connected after the container
                 started cannot be opened from inside it; exiting lets the kubelet restart the
                 container, and the new one can.
  MAX_INFER_FPS  cap on inferences per second per model, 0 = as fast as possible (default 0)
A frame is always the newest one: frames that arrive while an inference runs are counted
as "skipped", not queued, so memory stays flat when the model is slower than the camera.

USB3 Vision on Windows: Aravis uses libusb, which needs the WinUSB driver on the camera and, in a
container, either the USB hub device class besides the USB device class or the libusb build of
libusb-container/ (see the device plugin, resource usb3vision.org/camera). When no USB camera is found, usb_probe.py is run once to show what
libusb can see.
"""
import ctypes as C
import json
import os
import subprocess
import sys
import threading
import time
import urllib.request

import numpy as np

env = os.environ.get
ARV_BUFFER_STATUS_SUCCESS = 0
PIX_RGB8, PIX_BGR8 = 0x02180014, 0x02180015
# single-channel formats: PFNC id -> (bytes per pixel, right shift to 8 bit). Bayer is used as grey.
PIX_MONO = {0x01080001: (1, 0), 0x01080008: (1, 0), 0x01080009: (1, 0), 0x0108000A: (1, 0), 0x0108000B: (1, 0),
            0x01100003: (2, 2), 0x0110000C: (2, 2), 0x0110000D: (2, 2), 0x0110000E: (2, 2), 0x0110000F: (2, 2),
            0x01100005: (2, 4), 0x01100010: (2, 4), 0x01100011: (2, 4), 0x01100012: (2, 4), 0x01100013: (2, 4),
            0x01100007: (2, 8)}
PROTOCOLS = {"gige": "GigEVision", "usb3": "USB3Vision", "fake": "Fake"}


def log(msg):
    print(time.strftime("%H:%M:%S"), msg, flush=True)


# ---------------------------------------------------------------- Aravis binding
class GError(C.Structure):
    _fields_ = [("domain", C.c_uint32), ("code", C.c_int), ("message", C.c_char_p)]


def load_aravis():
    here = os.path.dirname(os.path.abspath(__file__))
    if os.name == "nt":
        for d in (env("ARAVIS_DIR"), r"C:\aravis\bin", here):
            if d and os.path.isdir(d):
                os.add_dll_directory(d)
        lib, gobj, glib = "libaravis-0.8-0.dll", "libgobject-2.0-0.dll", "libglib-2.0-0.dll"
    else:
        lib, gobj, glib = "libaravis-0.8.so.0", "libgobject-2.0.so.0", "libglib-2.0.so.0"
    a, go, gl = C.CDLL(lib), C.CDLL(gobj), C.CDLL(glib)
    P, E = C.c_void_p, C.POINTER(C.POINTER(GError))
    sig = {
        "arv_update_device_list": (None, []),
        "arv_get_n_devices": (C.c_uint, []),
        "arv_get_device_id": (C.c_char_p, [C.c_uint]),
        "arv_get_device_protocol": (C.c_char_p, [C.c_uint]),
        "arv_get_device_serial_nbr": (C.c_char_p, [C.c_uint]),
        "arv_enable_interface": (None, [C.c_char_p]),
        "arv_camera_is_gv_device": (C.c_int, [P]),
        "arv_camera_is_uv_device": (C.c_int, [P]),
        "arv_camera_uv_set_usb_mode": (None, [P, C.c_int]),
        "arv_camera_set_pixel_format_from_string": (None, [P, C.c_char_p, E]),
        "arv_camera_get_pixel_format_as_string": (C.c_char_p, [P, E]),
        "arv_camera_set_acquisition_mode": (None, [P, C.c_int, E]),
        "arv_camera_clear_triggers": (None, [P, E]),
        "arv_camera_new": (P, [C.c_char_p, E]),
        "arv_camera_get_vendor_name": (C.c_char_p, [P, E]),
        "arv_camera_get_model_name": (C.c_char_p, [P, E]),
        "arv_camera_get_payload": (C.c_uint, [P, E]),
        "arv_camera_set_frame_rate": (None, [P, C.c_double, E]),
        "arv_camera_gv_set_packet_size": (None, [P, C.c_int, E]),
        "arv_camera_create_stream": (P, [P, P, P, E]),
        "arv_camera_start_acquisition": (None, [P, E]),
        "arv_camera_stop_acquisition": (None, [P, E]),
        "arv_buffer_new": (P, [C.c_size_t, P]),
        "arv_stream_push_buffer": (None, [P, P]),
        "arv_stream_timeout_pop_buffer": (P, [P, C.c_uint64]),
        "arv_buffer_get_status": (C.c_int, [P]),
        "arv_buffer_get_data": (P, [P, C.POINTER(C.c_size_t)]),
        "arv_buffer_get_image_width": (C.c_int, [P]),
        "arv_buffer_get_image_height": (C.c_int, [P]),
        "arv_buffer_get_image_pixel_format": (C.c_uint32, [P]),
    }
    for name, (res, args) in sig.items():
        f = getattr(a, name)
        f.restype, f.argtypes = res, args
    go.g_object_unref.argtypes = [P]
    gl.g_clear_error.argtypes = [E]
    return a, go, gl


class NoCamera(RuntimeError):
    """Discovery found no matching camera."""


def usb_diagnose():
    """Run usb_probe.py next to this file: shows whether libusb can see and open the camera at all."""
    probe = os.path.join(os.path.dirname(os.path.abspath(__file__)), "usb_probe.py")
    if not os.path.exists(probe):
        return
    try:
        out = subprocess.run([sys.executable, probe], capture_output=True, text=True, timeout=60).stdout
        for line in out.splitlines():
            log("usb: " + line)
        log("usb: 0 devices = no hub device class in this container; open=LIBUSB_ERROR_NOT_SUPPORTED on the camera "
            "= no WinUSB driver on the host (installer/winusb-bind.ps1)")
    except Exception as e:
        log(f"usb probe failed: {e}")


class Camera:
    """One Aravis camera + stream. Raises RuntimeError when the camera cannot be opened."""

    def __init__(self, arv, gobj, glib, addr, n_buffers=8):
        self.arv, self.gobj, self.glib = arv, gobj, glib
        self.cam = self.stream = None
        want = env("CAM_PROTOCOL", "any").lower()
        if not addr:
            arv.arv_update_device_list()
            found = []
            for i in range(arv.arv_get_n_devices()):
                found.append(((arv.arv_get_device_id(i) or b"").decode(), (arv.arv_get_device_protocol(i) or b"").decode(),
                              (arv.arv_get_device_serial_nbr(i) or b"").decode()))
            ok = [d for d in found if (want == "any" or d[1] == PROTOCOLS.get(want, want))
                  and (not env("CAM_SERIAL") or d[2] == env("CAM_SERIAL"))]
            if not ok:
                others = ", ".join(f"{d[0]} ({d[1]})" for d in found) or "none"
                raise NoCamera(f"no {'' if want == 'any' else PROTOCOLS.get(want, want) + ' '}camera found by discovery "
                               f"(devices seen: {others})")
            addr = ok[0][0]
        self.addr = addr
        self.cam = self._call(arv.arv_camera_new, addr.encode())
        if not self.cam:
            raise RuntimeError(f"camera {addr} not found")
        self.name = "%s %s" % (self._call(arv.arv_camera_get_vendor_name, self.cam).decode(),
                               self._call(arv.arv_camera_get_model_name, self.cam).decode())
        self.gv, self.uv = bool(arv.arv_camera_is_gv_device(self.cam)), bool(arv.arv_camera_is_uv_device(self.cam))
        self.kind = "GigE Vision" if self.gv else "USB3 Vision" if self.uv else "other"
        if self.gv:
            self._call(arv.arv_camera_gv_set_packet_size, self.cam, int(env("CAM_PACKET", "1400")))
        if self.uv and env("CAM_USB_MODE"):
            arv.arv_camera_uv_set_usb_mode(self.cam, 0 if env("CAM_USB_MODE").lower() == "sync" else 1)
        # a real camera may come up in trigger or single-frame mode: make it free-running
        for what, fn, args in (("trigger off", arv.arv_camera_clear_triggers, ()),
                               ("continuous acquisition", arv.arv_camera_set_acquisition_mode, (0,))):
            try:
                self._call(fn, self.cam, *args)
            except RuntimeError as e:
                log(f"note: {what} not set: {e}")
        if env("CAM_PIXEL_FORMAT"):
            self._call(arv.arv_camera_set_pixel_format_from_string, self.cam, env("CAM_PIXEL_FORMAT").encode())
        self.pixel_format = (self._call(arv.arv_camera_get_pixel_format_as_string, self.cam) or b"?").decode()
        if env("CAM_FPS"):
            self._call(arv.arv_camera_set_frame_rate, self.cam, float(env("CAM_FPS")))
        payload = self._call(arv.arv_camera_get_payload, self.cam)
        self.stream = self._call(arv.arv_camera_create_stream, self.cam, None, None)
        if not self.stream:
            raise RuntimeError("could not create the stream")
        # A fixed, large receive buffer: the default (one payload) drops packets when the
        # sender bursts, which shows up as resend requests and incomplete frames.
        if self.gv:
            gobj.g_object_set(C.c_void_p(self.stream), b"socket-buffer", C.c_int(1),
                              b"socket-buffer-size", C.c_int(int(env("CAM_SOCKET_BUFFER", str(16 << 20)))),
                              C.c_void_p(None))
        for _ in range(n_buffers):
            arv.arv_stream_push_buffer(self.stream, arv.arv_buffer_new(payload, None))
        self._call(arv.arv_camera_start_acquisition, self.cam)

    def _call(self, fn, *args):
        err = C.POINTER(GError)()
        res = fn(*args, C.byref(err))
        if err:
            msg = err.contents.message.decode(errors="replace")
            self.glib.g_clear_error(C.byref(err))
            raise RuntimeError(f"{fn.__name__}: {msg}")
        return res

    def pop(self, timeout_s=2.0):
        """Return (frame HxWx3 uint8 or None, complete?) - None on timeout."""
        arv = self.arv
        buf = arv.arv_stream_timeout_pop_buffer(self.stream, int(timeout_s * 1e6))
        if not buf:
            return None, False
        try:
            if arv.arv_buffer_get_status(buf) != ARV_BUFFER_STATUS_SUCCESS:
                return None, True
            size = C.c_size_t()
            ptr = arv.arv_buffer_get_data(buf, C.byref(size))
            w, h = arv.arv_buffer_get_image_width(buf), arv.arv_buffer_get_image_height(buf)
            fmt = arv.arv_buffer_get_image_pixel_format(buf)
            raw = np.frombuffer(C.string_at(ptr, size.value), dtype=np.uint8)   # copy out
            if fmt == PIX_RGB8:
                img = raw[:w * h * 3].reshape(h, w, 3)
            elif fmt == PIX_BGR8:
                img = raw[:w * h * 3].reshape(h, w, 3)[:, :, ::-1]
            elif fmt in PIX_MONO:
                nbytes, shift = PIX_MONO[fmt]
                if nbytes == 1:
                    grey = raw[:w * h]
                else:                      # 10/12/16 bit, little endian, unpacked: keep the top 8 bits
                    grey = (raw[:w * h * 2].view("<u2") >> shift).astype(np.uint8)
                img = np.repeat(grey.reshape(h, w, 1), 3, axis=2)
            else:
                raise RuntimeError(f"unsupported pixel format 0x{fmt:08x}")
            return img, True
        finally:
            arv.arv_stream_push_buffer(self.stream, buf)

    def close(self):
        try:
            if self.cam:
                self._call(self.arv.arv_camera_stop_acquisition, self.cam)
        except RuntimeError:
            pass
        for o in (self.stream, self.cam):
            if o:
                self.gobj.g_object_unref(o)
        self.cam = self.stream = None


# ---------------------------------------------------------------- OVMS client
class Model:
    def __init__(self, base, name):
        self.base, self.name = base, name
        with urllib.request.urlopen(f"{base}/v2/models/{name}", timeout=30) as r:
            m = json.load(r)
        i, o = m["inputs"][0], m["outputs"][0]
        self.input, self.output = i["name"], o["name"]
        shape = [int(d) for d in i["shape"]]
        self.h, self.w = shape[2], shape[3]                    # NCHW
        self.lat = []
        self.ok = self.err = 0
        self.last = ""

    def infer(self, img):
        # nearest-neighbour resize + NCHW float32 0..1 (enough for a pipeline/stability test)
        ys = np.arange(self.h) * img.shape[0] // self.h
        xs = np.arange(self.w) * img.shape[1] // self.w
        t = img[ys][:, xs].transpose(2, 0, 1).astype(np.float32) / 255.0
        raw = t.tobytes()
        hdr = json.dumps({
            "inputs": [{"name": self.input, "shape": [1, 3, self.h, self.w], "datatype": "FP32",
                        "parameters": {"binary_data_size": len(raw)}}],
            "outputs": [{"name": self.output, "parameters": {"binary_data": True}}]}).encode()
        rq = urllib.request.Request(
            f"{self.base}/v2/models/{self.name}/infer", data=hdr + raw, method="POST",
            headers={"Inference-Header-Content-Length": str(len(hdr)),
                     "Content-Type": "application/octet-stream"})
        t0 = time.monotonic()
        with urllib.request.urlopen(rq, timeout=60) as r:
            body = r.read()
            hl = int(r.headers.get("Inference-Header-Content-Length", "0"))
        self.lat.append((time.monotonic() - t0) * 1000)
        out = json.loads(body[:hl] if hl else body)["outputs"][0]
        a = np.frombuffer(body[hl:], dtype=np.float32).reshape(out["shape"]) if hl else np.array(out["data"])
        if a.ndim == 3:        # yolo (1, 4+classes, anchors): count confident anchors
            self.last = "det=%d" % int((a[0, 4:, :].max(axis=0) > 0.25).sum())
        else:
            self.last = "top1=%d" % int(a.reshape(-1).argmax())


def pct(v, p):
    return sorted(v)[min(len(v) - 1, int(len(v) * p))] if v else 0.0


def main():
    base = env("OVMS_URL")
    if not base:
        sys.exit("OVMS_URL is required")
    names = [m.strip() for m in env("MODELS", "mobilenet,yolov5su").split(",") if m.strip()]
    report = float(env("REPORT", "30"))
    cap = float(env("MAX_INFER_FPS", "0"))
    arv, gobj, glib = load_aravis()
    if env("CAM_FAKE") == "1":
        arv.arv_enable_interface(b"Fake")

    models = None
    while models is None:
        try:
            models = [Model(base, n) for n in names]
        except Exception as e:
            log(f"waiting for OVMS at {base}: {e}")
            time.sleep(5)
    log("models: " + ", ".join(f"{m.name} {m.w}x{m.h}" for m in models))

    latest = {"img": None, "seq": 0}
    st = {"frames": 0, "bad": 0, "timeouts": 0, "reconnects": 0, "skipped": 0}
    lock = threading.Lock()

    idle_limit = float(env("CAM_IDLE_TIMEOUT", "10"))
    exit_after = float(env("CAM_EXIT_AFTER", "0"))
    diag = {"done": env("CAM_FAKE") == "1"}

    def grab_loop():
        cam = None
        down_since = None            # start of the current period without frames
        while True:
            try:
                if cam is None:
                    cam = Camera(arv, gobj, glib, env("CAM_ADDR", ""))
                    log(f"camera: {cam.name} at {cam.addr} ({cam.kind}, {cam.pixel_format})")
                    idle = 0
                img, got = cam.pop(2.0)
                if not got:
                    st["timeouts"] += 1
                    idle += 1
                    if idle * 2 >= idle_limit:  # no buffer for CAM_IDLE_TIMEOUT s: camera gone, reopen
                        raise RuntimeError(f"no frames for {idle_limit:.0f} s")
                    continue
                idle = 0
                down_since = None
                if img is None:
                    st["bad"] += 1
                    continue
                with lock:
                    st["frames"] += 1
                    latest["img"], latest["seq"] = img, latest["seq"] + 1
            except Exception as e:
                if isinstance(e, NoCamera) and env("CAM_PROTOCOL", "any").lower() == "usb3" and not diag["done"]:
                    diag["done"] = True
                    usb_diagnose()
                down_since = down_since or time.time()
                if exit_after and time.time() - down_since >= exit_after:
                    log(f"camera error: {e}; no camera for {time.time() - down_since:.0f} s, exiting so the "
                        "container is restarted (CAM_EXIT_AFTER)")
                    os._exit(3)
                log(f"camera error: {e}; reconnecting in 3 s")
                st["reconnects"] += 1
                if cam is not None:
                    cam.close()
                    cam = None
                time.sleep(3)

    threading.Thread(target=grab_loop, daemon=True).start()

    seen, t_rep, t0 = 0, time.monotonic(), time.monotonic()
    prev = dict(st)
    while True:
        with lock:
            img, seq = latest["img"], latest["seq"]
        if img is None or seq == seen:
            time.sleep(0.005)
        else:
            st["skipped"] += seq - seen - 1 if seen else 0
            seen = seq
            t_loop = time.monotonic()
            for m in models:
                try:
                    m.infer(img)
                    m.ok += 1
                except Exception as e:
                    m.err += 1
                    m.last = f"ERR {type(e).__name__}"
            if cap > 0:
                time.sleep(max(0.0, 1.0 / cap - (time.monotonic() - t_loop)))
        now = time.monotonic()
        if now - t_rep >= report:
            d = {k: st[k] - prev[k] for k in st}
            prev = dict(st)
            parts = []
            for m in models:
                parts.append(f"{m.name}: ok={m.ok} err={m.err} p50={pct(m.lat, .5):.0f}ms "
                             f"p99={pct(m.lat, .99):.0f}ms {m.last}")
                m.lat = m.lat[-2000:]
            log(f"[{now - t0:6.0f}s] cam {d['frames'] / (now - t_rep):.1f} fps frames={st['frames']} "
                f"bad={st['bad']} timeouts={st['timeouts']} reconnects={st['reconnects']} "
                f"skipped={st['skipped']} | " + " | ".join(parts))
            t_rep = now


if __name__ == "__main__":
    main()
