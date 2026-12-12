#!/usr/bin/env python3
"""gvsim - a GigE Vision camera simulator.

Implements the device side of GVCP (control, UDP 3956) and GVSP (streaming) well enough
for third-party GigE Vision stacks (Basler pylon, Hikrobot MVS, Aravis) to discover,
open, configure and stream from it:

  * discovery (unicast/broadcast), FORCEIP ack
  * READREG / WRITEREG (concatenated), READMEM / WRITEMEM, PACKETRESEND
  * control-channel privilege (open / control / exclusive) with heartbeat timeout
  * GigE Vision 1.2 bootstrap register map, GenICam XML served from device memory
  * GVSP image leader/payload/trailer, test packets with don't-fragment, resends
  * free-running or software-triggered acquisition; Continuous/SingleFrame/MultiFrame
"""
import argparse
try:
    import fcntl
except ImportError:      # Windows (container): no ioctl, see iface_info
    fcntl = None
import logging
import os
import socket
import struct
import threading
import time
import uuid

import numpy as np

log = logging.getLogger("gvsim")

GVCP_PORT = 3956

# GVCP commands / acks
DISCOVERY_CMD, DISCOVERY_ACK = 0x0002, 0x0003
FORCEIP_CMD, FORCEIP_ACK = 0x0004, 0x0005
PACKETRESEND_CMD = 0x0040
READREG_CMD, READREG_ACK = 0x0080, 0x0081
WRITEREG_CMD, WRITEREG_ACK = 0x0082, 0x0083
READMEM_CMD, READMEM_ACK = 0x0084, 0x0085
WRITEMEM_CMD, WRITEMEM_ACK = 0x0086, 0x0087

# GVCP status codes
ST_SUCCESS = 0x0000
ST_NOT_IMPLEMENTED = 0x8001
ST_INVALID_PARAMETER = 0x8002
ST_INVALID_ADDRESS = 0x8003
ST_WRITE_PROTECT = 0x8004
ST_BAD_ALIGNMENT = 0x8005
ST_ACCESS_DENIED = 0x8006

# Bootstrap registers (GigE Vision 1.2)
R_VERSION = 0x0000
R_DEVICE_MODE = 0x0004
R_MAC_HIGH = 0x0008
R_MAC_LOW = 0x000C
R_IP_CFG_SUPPORTED = 0x0010
R_IP_CFG_CURRENT = 0x0014
R_CURRENT_IP = 0x0024
R_CURRENT_MASK = 0x0034
R_CURRENT_GW = 0x0044
R_MANUFACTURER = 0x0048
R_MODEL = 0x0068
R_DEVICE_VERSION = 0x0088
R_MANUFACTURER_INFO = 0x00A8
R_SERIAL = 0x00D8
R_USER_NAME = 0x00E8
R_FIRST_URL = 0x0200
R_SECOND_URL = 0x0400
R_N_INTERFACES = 0x0600
R_PERSISTENT_IP = 0x064C
R_PERSISTENT_MASK = 0x065C
R_PERSISTENT_GW = 0x066C
R_LINK_SPEED = 0x0670
R_N_MSG_CHANNELS = 0x0900
R_N_STREAM_CHANNELS = 0x0904
R_GVCP_CAPABILITY = 0x0934
R_HEARTBEAT_TIMEOUT = 0x0938
R_TS_FREQ_HIGH = 0x093C
R_TS_FREQ_LOW = 0x0940
R_TS_CONTROL = 0x0944
R_TS_VALUE_HIGH = 0x0948
R_TS_VALUE_LOW = 0x094C
R_DISCOVERY_ACK_DELAY = 0x0950
R_GVCP_CONFIG = 0x0954
R_PENDING_TIMEOUT = 0x0958
R_SWITCHOVER_KEY = 0x095C
R_CCP = 0x0A00
R_MCP = 0x0B00
R_MCDA = 0x0B10
R_MCTT = 0x0B14
R_MCRC = 0x0B18
R_MCSP = 0x0B1C
R_SCP0 = 0x0D00
R_SCPS0 = 0x0D04
R_SCPD0 = 0x0D08
R_SCDA0 = 0x0D18
R_SCSP0 = 0x0D1C
R_SCC0 = 0x0D20
R_SCCFG0 = 0x0D24
BOOTSTRAP_SIZE = 0x10000

# Bootstrap words the host may write, plus the user-name string block.
BOOT_WRITABLE = {
    R_IP_CFG_CURRENT, R_PERSISTENT_IP, R_PERSISTENT_MASK, R_PERSISTENT_GW,
    R_HEARTBEAT_TIMEOUT, R_TS_CONTROL, R_GVCP_CONFIG, R_SWITCHOVER_KEY, R_CCP,
    R_MCP, R_MCDA, R_MCTT, R_MCRC, R_SCP0, R_SCPS0, R_SCPD0, R_SCDA0, R_SCCFG0,
} | set(range(R_USER_NAME, R_USER_NAME + 16, 4))

# Camera feature registers (must match genicam.xml)
FEAT = {
    "Width": 0x30000, "Height": 0x30004, "OffsetX": 0x30008, "OffsetY": 0x3000C,
    "PixelFormat": 0x30010, "SensorWidth": 0x30014, "SensorHeight": 0x30018,
    "PayloadSize": 0x30024, "AcquisitionMode": 0x30028, "AcquisitionStart": 0x3002C,
    "AcquisitionStop": 0x30030, "AcquisitionFrameRate": 0x30034, "ExposureTime": 0x30038,
    "Gain": 0x3003C, "TriggerMode": 0x30040, "TriggerSource": 0x30044,
    "TriggerSoftware": 0x30048, "TriggerSelector": 0x3004C, "TLParamsLocked": 0x30050,
    "TestPattern": 0x30054, "AcquisitionFrameCount": 0x30058,
    "AcquisitionFrameRateEnable": 0x3005C, "ExposureAuto": 0x30064, "GainAuto": 0x30068,
    "DeviceScanType": 0x3007C,
}
FEAT_ADDR = {v: k for k, v in FEAT.items()}
FEAT_FLOAT = {"AcquisitionFrameRate", "ExposureTime", "Gain"}
FEAT_RO = {"SensorWidth", "SensorHeight", "PayloadSize", "DeviceScanType"}
FEAT_LOCKED = {"Width", "Height", "PixelFormat"}  # read-only while TLParamsLocked
FEAT_COMMANDS = {"AcquisitionStart", "AcquisitionStop", "TriggerSoftware"}  # always read 0

XML_ADDR = 0x00100000

PIXEL_FORMATS = {  # PFNC code -> (name, bytes per pixel)
    0x01080001: ("Mono8", 1),
    0x01100007: ("Mono16", 2),
    0x01080009: ("BayerRG8", 1),
    0x02180014: ("RGB8", 3),
}
PIXEL_BY_NAME = {v[0]: k for k, v in PIXEL_FORMATS.items()}

IP_UDP_OVERHEAD = 28
GVSP_HEADER = 8
IP_MTU_DISCOVER, IP_PMTUDISC_DONT, IP_PMTUDISC_DO = 10, 0, 2
IP_DONTFRAGMENT_WIN = 14


def iface_info_windows():
    """Windows: SIM_IP/SIM_MASK/SIM_GW override; otherwise the address of the default route."""
    env = os.environ.get
    ip = env("SIM_IP")
    if not ip:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect((env("SIM_PROBE_ADDR", "10.255.255.255"), 9))
            ip = s.getsockname()[0]
        finally:
            s.close()
    mac = uuid.getnode().to_bytes(6, "big")
    return ip, env("SIM_MASK", "255.255.0.0"), mac, env("SIM_GW", "0.0.0.0")


class GvcpError(Exception):
    def __init__(self, status):
        super().__init__(f"GVCP status 0x{status:04x}")
        self.status = status


def iface_info(name):
    """Return (ip, netmask, mac bytes, gateway) of a network interface."""
    if fcntl is None:
        return iface_info_windows()
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    req = struct.pack("256s", name.encode()[:15])
    ip = socket.inet_ntoa(fcntl.ioctl(s.fileno(), 0x8915, req)[20:24])       # SIOCGIFADDR
    mask = socket.inet_ntoa(fcntl.ioctl(s.fileno(), 0x891B, req)[20:24])     # SIOCGIFNETMASK
    mac = fcntl.ioctl(s.fileno(), 0x8927, req)[18:24]                        # SIOCGIFHWADDR
    s.close()
    gw = "0.0.0.0"
    try:
        with open("/proc/net/route") as f:
            for line in f.readlines()[1:]:
                p = line.split()
                if p[0] == name and p[1] == "00000000":
                    gw = socket.inet_ntoa(struct.pack("<I", int(p[2], 16)))
    except OSError:
        pass
    return ip, mask, mac, gw


def lfsr_bytes(n):
    """Test-packet filler: x^16 + x^15 + x^13 + x^4 + 1 LFSR sequence."""
    out, state = bytearray(n), 0xACE1
    for i in range(n):
        bit = ((state >> 15) ^ (state >> 14) ^ (state >> 12) ^ (state >> 3)) & 1
        state = ((state << 1) | bit) & 0xFFFF
        out[i] = state & 0xFF
    return bytes(out)


class ImageSource:
    """Generates synthetic frames; a 32-bit frame counter is encoded in the top-left blocks."""

    def __init__(self, image_path=None):
        self.scene = None
        if image_path:
            from PIL import Image  # optional dependency
            self.scene = np.asarray(Image.open(image_path).convert("RGB"))
            log.info("image source: %s %s", image_path, self.scene.shape)
        self._grid_key = None

    def _grid(self, w, h):
        if self._grid_key != (w, h):
            yy, xx = np.mgrid[0:h, 0:w]
            self._diag = (xx + yy).astype(np.int32)
            self._xx = xx
            self._grid_key = (w, h)
        return self._diag

    def rgb(self, w, h, ox, oy, frame, pattern, sensor):
        sw, sh = sensor
        if pattern == 0 and self.scene is not None:
            sy, sx = self.scene.shape[:2]
            ys = (np.arange(oy, oy + h) * sy // sh) % sy
            xs = (np.arange(ox, ox + w) * sx // sw + frame * 2) % sx
            return self.scene[ys][:, xs], False
        if pattern == 3:
            return np.zeros((h, w), np.uint8), True
        if pattern == 4:
            return np.full((h, w), 255, np.uint8), True
        if pattern == 2:
            bars = np.array([[255, 255, 255], [255, 255, 0], [0, 255, 255], [0, 255, 0],
                             [255, 0, 255], [255, 0, 0], [0, 0, 255], [0, 0, 0]], np.uint8)
            self._grid(w, h)
            idx = ((self._xx + ox + frame * 4) * 8 // sw) % 8
            return bars[idx], False
        diag = self._grid(w, h)
        gray = ((diag + ox + oy + frame * 3) & 0xFF).astype(np.uint8)
        return gray, True

    def frame(self, w, h, ox, oy, pixfmt, frame, pattern, sensor, scale):
        img, is_gray = self.rgb(w, h, ox, oy, frame, pattern, sensor)
        if scale != 1.0:
            img = np.clip(img.astype(np.float32) * scale, 0, 255).astype(np.uint8)
        name = PIXEL_FORMATS[pixfmt][0]
        if name in ("Mono8", "Mono16"):
            gray = img if is_gray else (img @ np.array([77, 150, 29], np.uint16) >> 8).astype(np.uint8)
            gray = np.array(gray, copy=True)
            self._stamp(gray, frame, 255)
            if name == "Mono8":
                return gray.tobytes()
            return (gray.astype("<u2") * 257).tobytes()
        rgb = np.repeat(img[:, :, None], 3, axis=2) if is_gray else np.array(img, copy=True)
        self._stamp(rgb, frame, 255)
        if name == "RGB8":
            return rgb.tobytes()
        bayer = np.empty((h, w), np.uint8)  # RGGB
        bayer[0::2, 0::2] = rgb[0::2, 0::2, 0]
        bayer[0::2, 1::2] = rgb[0::2, 1::2, 1]
        bayer[1::2, 0::2] = rgb[1::2, 0::2, 1]
        bayer[1::2, 1::2] = rgb[1::2, 1::2, 2]
        return bayer.tobytes()

    @staticmethod
    def _stamp(img, frame, hi, block=8):
        """Frame counter as 32 black/white blocks along the top-left edge."""
        for bit in range(32):
            x0 = bit * block
            if x0 + block > img.shape[1] or block > img.shape[0]:
                break
            img[0:block, x0:x0 + block] = hi if (frame >> (31 - bit)) & 1 else 0


class Camera:
    def __init__(self, args):
        self.args = args
        self.lock = threading.RLock()
        self.boot = bytearray(BOOTSTRAP_SIZE)
        self.t0 = time.monotonic_ns()
        self.controller = None       # (ip, port) of the primary application
        self.last_heartbeat = 0.0
        self.acquiring = False
        self.frames_left = 0
        self.sw_triggers = 0
        self.block_id = 0
        self.frame_counter = 0
        self.resend_ring = {}        # block_id -> list of packets (index = packet id)
        self.images = ImageSource(args.image)
        self.stats = {"frames": 0, "packets": 0, "resent": 0, "test_packets": 0}

        self.ip, self.mask, mac, self.gw = iface_info(args.iface)
        if args.mac_oui:  # keep the NIC-specific half so several simulators stay unique
            mac = bytes(int(b, 16) for b in args.mac_oui.split(":")) + mac[3:]
        if args.mac:
            mac = bytes(int(b, 16) for b in args.mac.split(":"))
        self.mac = mac
        sw, sh = args.width, args.height
        pix = PIXEL_BY_NAME[args.pixel_format]
        self.feat = {
            "Width": sw, "Height": sh, "OffsetX": 0, "OffsetY": 0, "PixelFormat": pix,
            "SensorWidth": sw, "SensorHeight": sh, "AcquisitionMode": 0,
            "AcquisitionFrameRate": float(args.fps), "ExposureTime": 10000.0, "Gain": 0.0,
            "TriggerMode": 0, "TriggerSource": 0, "TriggerSelector": 0, "TLParamsLocked": 0,
            "TestPattern": 0, "AcquisitionFrameCount": 10, "AcquisitionFrameRateEnable": 1,
            "ExposureAuto": 0, "GainAuto": 0, "DeviceScanType": 0,
        }

        xml = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "genicam.xml"),
                   encoding="utf-8").read()
        xml = (xml.replace("{{VENDOR}}", args.vendor).replace("{{MODEL}}", args.model)
                  .replace("{{VERSION_GUID}}", str(uuid.uuid5(uuid.NAMESPACE_URL,
                           f"gvsim/{args.vendor}/{args.model}/{sw}x{sh}")).upper()))
        self.xml = xml.encode("utf-8")
        self.xml_padded = self.xml + b"\0" * (-len(self.xml) % 4)
        self._init_bootstrap()

        # sockets: GVCP (bound to all addresses so broadcasts arrive) and GVSP
        self.gvcp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.gvcp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.gvcp.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        self.gvcp.bind(("0.0.0.0", GVCP_PORT))
        self.gvcp.settimeout(0.1)
        self.gvsp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.gvsp.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 4 << 20)
        self._df = None
        self._set_df(False)
        self.gvsp.bind((self.ip, 0))
        self._w32(R_SCSP0, self.gvsp.getsockname()[1])

    # ---------------------------------------------------------------- registers
    def _w32(self, addr, value):
        struct.pack_into(">I", self.boot, addr, value & 0xFFFFFFFF)

    def _r32(self, addr):
        return struct.unpack_from(">I", self.boot, addr)[0]

    def _wstr(self, addr, text, size):
        raw = text.encode()[: size - 1]
        self.boot[addr:addr + size] = raw + b"\0" * (size - len(raw))

    def _init_bootstrap(self):
        a = self.args
        self._w32(R_VERSION, (1 << 16) | 2)                 # GigE Vision 1.2
        self._w32(R_DEVICE_MODE, 0x80000001)                # big-endian, transmitter, UTF-8
        self._w32(R_MAC_HIGH, int.from_bytes(self.mac[:2], "big"))
        self._w32(R_MAC_LOW, int.from_bytes(self.mac[2:], "big"))
        self._w32(R_IP_CFG_SUPPORTED, 0x80000007)           # PAUSE rx + LLA/DHCP/Persistent
        self._w32(R_IP_CFG_CURRENT, 0x00000005)             # LLA + Persistent IP
        for reg, val in ((R_CURRENT_IP, self.ip), (R_CURRENT_MASK, self.mask), (R_CURRENT_GW, self.gw),
                         (R_PERSISTENT_IP, self.ip), (R_PERSISTENT_MASK, self.mask),
                         (R_PERSISTENT_GW, self.gw)):
            self.boot[reg:reg + 4] = socket.inet_aton(val)
        self._wstr(R_MANUFACTURER, a.vendor, 32)
        self._wstr(R_MODEL, a.model, 32)
        self._wstr(R_DEVICE_VERSION, a.device_version, 32)
        self._wstr(R_MANUFACTURER_INFO, "gvsim GigE Vision camera simulator", 48)
        self._wstr(R_SERIAL, a.serial, 16)
        self._wstr(R_USER_NAME, a.user_name, 16)
        self._wstr(R_FIRST_URL, f"Local:gvsim.xml;{XML_ADDR:X};{len(self.xml):X}", 512)
        self._w32(R_N_INTERFACES, 1)
        self._w32(R_LINK_SPEED, 1000)
        self._w32(R_N_MSG_CHANNELS, 0)
        self._w32(R_N_STREAM_CHANNELS, 1)
        # user-defined name, serial number, heartbeat disable | writemem, packet resend, concatenation
        self._w32(R_GVCP_CAPABILITY, 0xE0000007)
        self._w32(R_HEARTBEAT_TIMEOUT, 3000)
        self._w32(R_TS_FREQ_HIGH, 0)
        self._w32(R_TS_FREQ_LOW, 1_000_000_000)              # timestamps in ns
        self._w32(R_PENDING_TIMEOUT, 500)
        self._w32(R_SCPS0, 1500)
        self._w32(R_SCC0, 0x00000001)                        # SCSPx supported

    def payload_size(self):
        f = self.feat
        return f["Width"] * f["Height"] * PIXEL_FORMATS[f["PixelFormat"]][1]

    def _feat_read(self, addr):
        name = FEAT_ADDR.get(addr)
        if name is None:
            raise GvcpError(ST_INVALID_ADDRESS)
        if name in FEAT_COMMANDS:
            return b"\0\0\0\0"
        if name == "PayloadSize":
            return struct.pack(">I", self.payload_size())
        if name in FEAT_FLOAT:
            return struct.pack(">f", self.feat[name])
        return struct.pack(">I", self.feat[name])

    def _feat_write(self, addr, raw):
        name = FEAT_ADDR.get(addr)
        if name is None:
            raise GvcpError(ST_INVALID_ADDRESS)
        if name in FEAT_RO or (name in FEAT_LOCKED and self.feat["TLParamsLocked"]):
            raise GvcpError(ST_WRITE_PROTECT)
        if name in FEAT_FLOAT:
            value = struct.unpack(">f", raw)[0]
        else:
            value = struct.unpack(">I", raw)[0]
        f = self.feat
        if name == "AcquisitionStart":
            if value:
                self.acquiring = True
                self.frames_left = {0: -1, 1: 1, 2: f["AcquisitionFrameCount"]}.get(f["AcquisitionMode"], -1)
                log.info("AcquisitionStart (%dx%d %s, mode=%d)", f["Width"], f["Height"],
                         PIXEL_FORMATS[f["PixelFormat"]][0], f["AcquisitionMode"])
            return
        if name == "AcquisitionStop":
            if value:
                self.acquiring = False
                log.info("AcquisitionStop")
            return
        if name == "TriggerSoftware":
            if value:
                self.sw_triggers += 1
            return
        if name == "PixelFormat" and value not in PIXEL_FORMATS:
            raise GvcpError(ST_INVALID_PARAMETER)
        if name in ("Width", "OffsetX") and (
                (value if name == "Width" else f["Width"]) + (value if name == "OffsetX" else f["OffsetX"])
                > f["SensorWidth"] or (name == "Width" and value < 16)):
            raise GvcpError(ST_INVALID_PARAMETER)
        if name in ("Height", "OffsetY") and (
                (value if name == "Height" else f["Height"]) + (value if name == "OffsetY" else f["OffsetY"])
                > f["SensorHeight"] or (name == "Height" and value < 1)):
            raise GvcpError(ST_INVALID_PARAMETER)
        f[name] = value

    def read_mem(self, addr, size):
        if addr + size <= BOOTSTRAP_SIZE:
            return bytes(self.boot[addr:addr + size])
        if XML_ADDR <= addr and addr + size <= XML_ADDR + len(self.xml_padded):
            return self.xml_padded[addr - XML_ADDR:addr - XML_ADDR + size]
        if addr % 4 or size % 4:
            raise GvcpError(ST_BAD_ALIGNMENT)
        return b"".join(self._feat_read(a) for a in range(addr, addr + size, 4))

    def write_mem(self, addr, data, src):
        if addr % 4 or len(data) % 4:
            raise GvcpError(ST_BAD_ALIGNMENT)
        for off in range(0, len(data), 4):
            self.write_reg(addr + off, struct.unpack_from(">I", data, off)[0], src)

    def write_reg(self, addr, value, src):
        if addr >= BOOTSTRAP_SIZE:
            self._feat_write(addr, struct.pack(">I", value))
            return
        if addr not in BOOT_WRITABLE:
            raise GvcpError(ST_WRITE_PROTECT if addr < BOOTSTRAP_SIZE else ST_INVALID_ADDRESS)
        if addr == R_CCP:
            self._write_ccp(value, src)
        elif addr == R_SCPS0:
            size = max(576, min(value & 0xFFFF, 9000)) & ~3
            self._w32(R_SCPS0, (value & 0x60000000) | size)  # keep DF / big-endian flags
            if value & 0x80000000:
                self._fire_test_packet(size, bool(value & 0x40000000))
            self._set_df(bool(value & 0x40000000))
        elif addr == R_TS_CONTROL:
            if value & 1:
                self.t0 = time.monotonic_ns()
            if value & 2:
                ts = self.timestamp()
                self._w32(R_TS_VALUE_HIGH, ts >> 32)
                self._w32(R_TS_VALUE_LOW, ts)
        elif addr == R_HEARTBEAT_TIMEOUT:
            self._w32(addr, max(value, 500))
        else:
            opened = addr == R_SCP0 and value & 0xFFFF and not self._r32(R_SCP0) & 0xFFFF
            self._w32(addr, value)
            if opened:
                # block_id restarts at 1 whenever the stream channel is opened; MVS treats
                # anything else as missing blocks
                self.block_id = 0
                self.resend_ring.clear()
            if addr == R_SCP0:
                log.info("stream channel -> %s:%d (packet size %d)",
                         socket.inet_ntoa(self.boot[R_SCDA0:R_SCDA0 + 4]), value & 0xFFFF,
                         self._r32(R_SCPS0) & 0xFFFF)

    def _write_ccp(self, value, src):
        if value & 0x3:
            if self.controller not in (None, src):
                raise GvcpError(ST_ACCESS_DENIED)
            if self.controller is None:
                log.info("control granted to %s:%d (%s)", src[0], src[1],
                         "exclusive" if value & 1 else "control")
            self.controller = src
            self.last_heartbeat = time.monotonic()
            self._w32(R_CCP, value & 0x7)
        else:
            if self.controller not in (None, src):
                raise GvcpError(ST_ACCESS_DENIED)
            if self.controller is not None:
                log.info("control released by %s:%d", src[0], src[1])
            self._release()

    def _release(self):
        self.controller = None
        self._w32(R_CCP, 0)
        self._w32(R_SCP0, 0)
        self.acquiring = False
        self.feat["TLParamsLocked"] = 0

    def timestamp(self):
        return time.monotonic_ns() - self.t0

    def check_heartbeat(self):
        with self.lock:
            if self.controller is None or self._r32(R_GVCP_CONFIG) & 1:
                return
            if (time.monotonic() - self.last_heartbeat) * 1000 > self._r32(R_HEARTBEAT_TIMEOUT):
                log.warning("heartbeat timeout: releasing control from %s:%d", *self.controller)
                self._release()

    # ---------------------------------------------------------------- GVCP
    def serve_gvcp(self):
        log.info("GVCP listening on %s:%d (MAC %s, serial %s)", self.ip, GVCP_PORT,
                 ":".join(f"{b:02x}" for b in self.mac), self.args.serial)
        while True:
            try:
                pkt, src = self.gvcp.recvfrom(2048)
            except socket.timeout:
                continue
            if len(pkt) < 8 or pkt[0] != 0x42:
                continue
            flags, cmd, length, req_id = pkt[1], *struct.unpack(">HHH", pkt[2:8])
            body = pkt[8:8 + length]
            try:
                with self.lock:
                    reply = self.handle(cmd, flags, body, src)
            except Exception:  # noqa: BLE001  never let one bad packet kill the server
                log.exception("error handling command 0x%04x", cmd)
                reply = (ST_INVALID_PARAMETER, cmd + 1, b"")
            if reply is None or not (flags & 0x01):
                continue
            status, ack, payload = reply
            out = struct.pack(">HHHH", status, ack, len(payload), req_id) + payload
            dst = ("255.255.255.255", src[1]) if cmd == DISCOVERY_CMD and flags & 0x10 else src
            self.gvcp.sendto(out, dst)

    def handle(self, cmd, flags, body, src):
        if cmd == DISCOVERY_CMD:
            log.debug("discovery from %s:%d", *src)
            return ST_SUCCESS, DISCOVERY_ACK, bytes(self.boot[0:0xF8])
        if cmd == FORCEIP_CMD:
            mac = body[2:8] if len(body) >= 8 else b""
            if mac != self.mac:
                return None
            return ST_SUCCESS, FORCEIP_ACK, b""
        if cmd == PACKETRESEND_CMD:
            self._resend(body)
            return None
        is_ctrl = self.controller == src
        if is_ctrl:
            self.last_heartbeat = time.monotonic()
        exclusive_other = self.controller is not None and not is_ctrl and self._r32(R_CCP) & 1

        if cmd == READREG_CMD:
            values, status = [], ST_SUCCESS
            for (addr,) in struct.iter_unpack(">I", body[: len(body) // 4 * 4]):
                try:
                    if exclusive_other and addr != R_CCP:
                        raise GvcpError(ST_ACCESS_DENIED)
                    if addr % 4:
                        raise GvcpError(ST_BAD_ALIGNMENT)
                    values.append(self.read_mem(addr, 4))
                except GvcpError as e:
                    status = e.status
                    break
            return status, READREG_ACK, b"".join(values)
        if cmd == WRITEREG_CMD:
            done, status = 0, ST_SUCCESS
            for addr, value in struct.iter_unpack(">II", body[: len(body) // 8 * 8]):
                try:
                    if self.controller is not None and not is_ctrl:
                        raise GvcpError(ST_ACCESS_DENIED)
                    if addr % 4:
                        raise GvcpError(ST_BAD_ALIGNMENT)
                    self.write_reg(addr, value, src)
                    done += 1
                except GvcpError as e:
                    status = e.status
                    log.debug("writereg 0x%x=0x%x -> 0x%04x", addr, value, e.status)
                    break
            return status, WRITEREG_ACK, struct.pack(">HH", 0, done)
        if cmd == READMEM_CMD:
            addr, count = struct.unpack(">IxxH", body[:8])
            try:
                if exclusive_other:
                    raise GvcpError(ST_ACCESS_DENIED)
                if count == 0 or count > 536:
                    raise GvcpError(ST_INVALID_PARAMETER)
                return ST_SUCCESS, READMEM_ACK, struct.pack(">I", addr) + self.read_mem(addr, count)
            except GvcpError as e:
                return e.status, READMEM_ACK, struct.pack(">I", addr)
        if cmd == WRITEMEM_CMD:
            addr, data = struct.unpack(">I", body[:4])[0], body[4:]
            try:
                if self.controller is not None and not is_ctrl:
                    raise GvcpError(ST_ACCESS_DENIED)
                self.write_mem(addr, data, src)
                return ST_SUCCESS, WRITEMEM_ACK, struct.pack(">HH", 0, len(data))
            except GvcpError as e:
                return e.status, WRITEMEM_ACK, struct.pack(">HH", 0, 0)
        log.debug("unsupported GVCP command 0x%04x", cmd)
        return ST_NOT_IMPLEMENTED, cmd + 1, b""

    # ---------------------------------------------------------------- GVSP
    def _stream_dest(self):
        port = self._r32(R_SCP0) & 0xFFFF
        ip = socket.inet_ntoa(self.boot[R_SCDA0:R_SCDA0 + 4])
        return (ip, port) if port and ip != "0.0.0.0" else None

    def _set_df(self, on):
        """IP don't-fragment: always for test packets, else only if the host set SCPS bit D."""
        if on != self._df:
            if os.name == "nt":
                self.gvsp.setsockopt(socket.IPPROTO_IP, IP_DONTFRAGMENT_WIN, 1 if on else 0)
            else:
                self.gvsp.setsockopt(socket.IPPROTO_IP, IP_MTU_DISCOVER, IP_PMTUDISC_DO if on else IP_PMTUDISC_DONT)
            self._df = on

    def _send(self, pkt, dest):
        try:
            self.gvsp.sendto(pkt, dest)
            return True
        except OSError as e:  # EMSGSIZE when packet > MTU with DF set, like a real camera
            log.debug("GVSP send failed (%d bytes): %s", len(pkt), e)
            return False

    def _fire_test_packet(self, size, dont_fragment):
        dest = self._stream_dest()
        if dest is None:
            return
        payload = b"\0" * GVSP_HEADER + lfsr_bytes(size - IP_UDP_OVERHEAD - GVSP_HEADER)
        self._set_df(True)
        ok = self._send(payload, dest)
        self._set_df(bool(self._r32(R_SCPS0) & 0x40000000))
        self.stats["test_packets"] += 1
        log.info("test packet %d bytes to %s:%d -> %s", size, *dest, "sent" if ok else "too big for path MTU")

    def _resend(self, body):
        if len(body) < 12:
            return
        _chan, block_id, first, last = struct.unpack(">HHII", body[:12])
        first &= 0xFFFFFF
        last &= 0xFFFFFF
        dest = self._stream_dest()
        packets = self.resend_ring.get(block_id)
        if dest is None or packets is None:
            log.info("resend request for unknown block %d (%d..%d)", block_id, first, last)
            return
        last = min(last, len(packets) - 1)
        for pid in range(first, last + 1):
            self._send(packets[pid], dest)
            self.stats["resent"] += 1
        log.info("resent block %d packets %d..%d", block_id, first, last)

    def _build_packets(self, block_id, ts, data):
        f = self.feat
        pkt_size = self._r32(R_SCPS0) & 0xFFFF
        chunk = pkt_size - IP_UDP_OVERHEAD - GVSP_HEADER
        hdr = lambda fmt, pid: struct.pack(">HHI", 0, block_id, (fmt << 24) | pid)  # noqa: E731
        packets = [hdr(1, 0) + struct.pack(">HHIIIIIIIHH", 0, 0x0001, ts >> 32, ts & 0xFFFFFFFF,
                                            f["PixelFormat"], f["Width"], f["Height"],
                                            f["OffsetX"], f["OffsetY"], 0, 0)]
        mv = memoryview(data)
        pid = 1
        for off in range(0, len(data), chunk):
            packets.append(hdr(3, pid) + mv[off:off + chunk])
            pid += 1
        packets.append(hdr(2, pid) + struct.pack(">HHI", 0, 0x0001, f["Height"]))
        return packets

    def stream_loop(self):
        next_t = time.monotonic()
        link_bps = self.args.link_mbps * 1e6
        while True:
            self.check_heartbeat()
            with self.lock:
                dest = self._stream_dest()
                ready = self.acquiring and dest is not None and self.frames_left != 0
                f = self.feat
                triggered = f["TriggerMode"] == 1
                if ready and triggered:
                    ready = self.sw_triggers > 0
                    if ready:
                        self.sw_triggers -= 1
                fps = f["AcquisitionFrameRate"] if f["AcquisitionFrameRateEnable"] else 200.0
            if not ready:
                time.sleep(0.002)
                next_t = time.monotonic()
                continue
            if not triggered:
                delay = next_t - time.monotonic()
                if delay > 0:
                    time.sleep(delay)
                next_t = max(next_t + 1.0 / max(fps, 0.001), time.monotonic() - 1.0)   # slow rates allowed (1 frame / 20 s)

            with self.lock:
                self.block_id = self.block_id % 0xFFFF + 1          # 16-bit, never 0
                self.frame_counter += 1
                block_id, frame = self.block_id, self.frame_counter
                w, h, ox, oy, pix = f["Width"], f["Height"], f["OffsetX"], f["OffsetY"], f["PixelFormat"]
                scale = (f["ExposureTime"] / 10000.0) * 10 ** (f["Gain"] / 20.0)
                pattern = f["TestPattern"]
                sensor = (f["SensorWidth"], f["SensorHeight"])
                ts = self.timestamp()
                if self.frames_left > 0:
                    self.frames_left -= 1
                    if self.frames_left == 0:
                        self.acquiring = False
            data = self.images.frame(w, h, ox, oy, pix, frame, pattern, sensor, scale)
            with self.lock:
                packets = self._build_packets(block_id, ts, data)
                self.resend_ring[block_id] = packets
                self.resend_ring.pop((block_id - self.args.resend_frames - 1) % 0xFFFF + 1, None)
            # pace like a real link so receivers see realistic burst rates
            t_start, sent_bytes = time.monotonic(), 0
            for i, pkt in enumerate(packets):
                self._send(pkt, dest)
                sent_bytes += len(pkt) + IP_UDP_OVERHEAD + 38     # + Ethernet framing
                if link_bps > 0 and i % 32 == 31:
                    ahead = sent_bytes * 8 / link_bps - (time.monotonic() - t_start)
                    if ahead > 0.0005:
                        time.sleep(ahead)
            send_ms = (time.monotonic() - t_start) * 1000
            if send_ms > 25:
                log.warning("block %d took %.1f ms to send", block_id, send_ms)
            self.stats["frames"] += 1
            self.stats["packets"] += len(packets)
            if self.stats["frames"] % max(1, int(self.args.log_every)) == 0:
                log.info("streamed %d frames (%d packets, %d resent) to %s:%d", self.stats["frames"],
                         self.stats["packets"], self.stats["resent"], *dest)


# Device identities reported over GVCP. Basler pylon only enumerates GigE devices whose
# manufacturer name is "Basler" and whose MAC carries Basler's OUI; other stacks
# (Hikrobot MVS, Aravis) accept any identity.
PROFILES = {
    "generic": {"vendor": "GVSim", "mac_oui": None},
    "basler": {"vendor": "Basler", "mac_oui": "00:30:53"},
}


def main():
    env = os.environ.get
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--iface", default=env("SIM_IFACE", "eth0"), help="network interface to serve on")
    p.add_argument("--profile", default=env("SIM_PROFILE", "generic"), choices=sorted(PROFILES),
                   help="device identity preset (vendor name + MAC OUI)")
    p.add_argument("--serial", default=env("SIM_SERIAL", "GVSIM0001"))
    p.add_argument("--vendor", default=env("SIM_VENDOR"), help="manufacturer name (overrides profile)")
    p.add_argument("--model", default=env("SIM_MODEL", "GVSim-1280M"))
    p.add_argument("--device-version", default=env("SIM_DEVICE_VERSION", "1.0.0"))
    p.add_argument("--user-name", default=env("SIM_USER_NAME", "sim"))
    p.add_argument("--mac-oui", default=env("SIM_MAC_OUI"), help="first 3 MAC bytes (overrides profile)")
    p.add_argument("--mac", default=env("SIM_MAC"), help="full MAC override (aa:bb:cc:dd:ee:ff)")
    p.add_argument("--width", type=int, default=int(env("SIM_WIDTH", "1280")))
    p.add_argument("--height", type=int, default=int(env("SIM_HEIGHT", "1024")))
    p.add_argument("--fps", type=float, default=float(env("SIM_FPS", "30")))
    p.add_argument("--pixel-format", default=env("SIM_PIXEL_FORMAT", "Mono8"), choices=sorted(PIXEL_BY_NAME))
    p.add_argument("--image", default=env("SIM_IMAGE"), help="optional image used as the scene (needs Pillow)")
    p.add_argument("--link-mbps", type=float, default=float(env("SIM_LINK_MBPS", "1000")),
                   help="emulated link speed for packet pacing (0 = unpaced)")
    p.add_argument("--resend-frames", type=int, default=int(env("SIM_RESEND_FRAMES", "8")))
    p.add_argument("--log-every", type=int, default=int(env("SIM_LOG_EVERY", "100")))
    p.add_argument("-v", "--verbose", action="store_true", default=env("SIM_VERBOSE") == "1")
    args = p.parse_args()
    profile = PROFILES[args.profile]
    args.vendor = args.vendor or profile["vendor"]
    args.mac_oui = args.mac_oui or profile["mac_oui"]
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO,
                        format="%(asctime)s %(levelname)s %(message)s")
    cam = Camera(args)
    log.info("gvsim: %s %s serial=%s %dx%d %s @ %.1f fps, XML %d bytes", args.vendor, args.model,
             args.serial, args.width, args.height, args.pixel_format, args.fps, len(cam.xml))
    def stream_guard():
        # A dead stream thread leaves a camera that answers GVCP but never sends a frame.
        # Exit instead, so the container runtime restarts the simulator.
        try:
            cam.stream_loop()
        except BaseException:
            log.exception("stream thread died - exiting")
            os._exit(1)
    threading.Thread(target=stream_guard, daemon=True, name="gvsp").start()
    cam.serve_gvcp()


if __name__ == "__main__":
    main()
