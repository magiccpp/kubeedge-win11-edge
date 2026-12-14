"""Lists what libusb can see (works in a container and on the host). Exit code = number of devices.

  usb_probe.py [-v]     -v = libusb debug log
Per device: bus/port path, VID:PID, class, speed, whether libusb_open works, and for USB3 Vision
devices (interface class EFh / subclass 05h) the interface protocols.
"""
import ctypes as C
import os
import sys

for d in (os.environ.get("ARAVIS_DIR"), r"C:\aravis\bin", os.path.dirname(os.path.abspath(globals().get("__file__", ".")))):
    if d and os.path.isdir(d) and hasattr(os, "add_dll_directory"):
        os.add_dll_directory(d)
usb = C.CDLL("libusb-1.0.dll" if os.name == "nt" else "libusb-1.0.so.0")


class DevDesc(C.Structure):
    _fields_ = [("bLength", C.c_uint8), ("bDescriptorType", C.c_uint8), ("bcdUSB", C.c_uint16),
                ("bDeviceClass", C.c_uint8), ("bDeviceSubClass", C.c_uint8), ("bDeviceProtocol", C.c_uint8),
                ("bMaxPacketSize0", C.c_uint8), ("idVendor", C.c_uint16), ("idProduct", C.c_uint16),
                ("bcdDevice", C.c_uint16), ("iManufacturer", C.c_uint8), ("iProduct", C.c_uint8),
                ("iSerialNumber", C.c_uint8), ("bNumConfigurations", C.c_uint8)]


class IfDesc(C.Structure):
    _fields_ = [("bLength", C.c_uint8), ("bDescriptorType", C.c_uint8), ("bInterfaceNumber", C.c_uint8),
                ("bAlternateSetting", C.c_uint8), ("bNumEndpoints", C.c_uint8), ("bInterfaceClass", C.c_uint8),
                ("bInterfaceSubClass", C.c_uint8), ("bInterfaceProtocol", C.c_uint8), ("iInterface", C.c_uint8),
                ("endpoint", C.c_void_p), ("extra", C.c_void_p), ("extra_length", C.c_int)]


class Iface(C.Structure):
    _fields_ = [("altsetting", C.POINTER(IfDesc)), ("num_altsetting", C.c_int)]


class CfgDesc(C.Structure):
    _fields_ = [("bLength", C.c_uint8), ("bDescriptorType", C.c_uint8), ("wTotalLength", C.c_uint16),
                ("bNumInterfaces", C.c_uint8), ("bConfigurationValue", C.c_uint8), ("iConfiguration", C.c_uint8),
                ("bmAttributes", C.c_uint8), ("MaxPower", C.c_uint8), ("interface", C.POINTER(Iface)),
                ("extra", C.c_void_p), ("extra_length", C.c_int)]


P = C.c_void_p
usb.libusb_init.argtypes = [C.POINTER(P)]
usb.libusb_get_device_list.argtypes = [P, C.POINTER(C.POINTER(P))]
usb.libusb_get_device_list.restype = C.c_ssize_t
usb.libusb_get_device_descriptor.argtypes = [P, C.POINTER(DevDesc)]
usb.libusb_get_bus_number.argtypes = [P]
usb.libusb_get_port_numbers.argtypes = [P, C.POINTER(C.c_uint8), C.c_int]
usb.libusb_get_device_speed.argtypes = [P]
usb.libusb_open.argtypes = [P, C.POINTER(P)]
usb.libusb_close.argtypes = [P]
usb.libusb_get_active_config_descriptor.argtypes = [P, C.POINTER(C.POINTER(CfgDesc))]
usb.libusb_free_config_descriptor.argtypes = [C.POINTER(CfgDesc)]
usb.libusb_get_string_descriptor_ascii.argtypes = [P, C.c_uint8, C.c_char_p, C.c_int]
usb.libusb_error_name.restype = C.c_char_p
usb.libusb_set_option.argtypes = [P, C.c_int, C.c_int]
SPEED = {0: "?", 1: "low", 2: "full", 3: "high", 4: "super", 5: "super+"}

ctx = P()
rc = usb.libusb_init(C.byref(ctx))
if rc:
    sys.exit("libusb_init: " + usb.libusb_error_name(rc).decode())
if "-v" in sys.argv:
    usb.libusb_set_option(ctx, 0, 4)          # LIBUSB_OPTION_LOG_LEVEL = debug
lst = C.POINTER(P)()
n = usb.libusb_get_device_list(ctx, C.byref(lst))
print(f"libusb sees {n} device(s)")
u3v = 0
for i in range(max(n, 0)):
    dev = lst[i]
    dd = DevDesc()
    usb.libusb_get_device_descriptor(dev, C.byref(dd))
    ports = (C.c_uint8 * 8)()
    k = usb.libusb_get_port_numbers(dev, ports, 8)
    path = "%d-%s" % (usb.libusb_get_bus_number(dev), ".".join(str(ports[j]) for j in range(max(k, 0))) or "root")
    ifs = []
    cfg = C.POINTER(CfgDesc)()
    if usb.libusb_get_active_config_descriptor(dev, C.byref(cfg)) == 0:
        for a in range(cfg.contents.bNumInterfaces):
            d = cfg.contents.interface[a].altsetting[0]
            ifs.append((d.bInterfaceClass, d.bInterfaceSubClass, d.bInterfaceProtocol))
        usb.libusb_free_config_descriptor(cfg)
    is_u3v = any(c == 0xEF and s == 0x05 for c, s, _ in ifs)
    u3v += is_u3v
    h = P()
    rc = usb.libusb_open(dev, C.byref(h))
    name = ""
    if rc == 0:
        buf = C.create_string_buffer(128)
        if dd.iProduct and usb.libusb_get_string_descriptor_ascii(h, dd.iProduct, buf, 128) > 0:
            name = buf.value.decode(errors="replace")
        usb.libusb_close(h)
    print("  %-8s %04x:%04x class %02x %-6s open=%-22s if=%s %s%s" % (
        path, dd.idVendor, dd.idProduct, dd.bDeviceClass, SPEED.get(usb.libusb_get_device_speed(dev), "?"),
        "ok" if rc == 0 else usb.libusb_error_name(rc).decode(),
        ",".join("%02x/%02x/%02x" % t for t in ifs) or "-", name, "   <-- USB3 Vision" if is_u3v else ""))
print(f"USB3 Vision devices: {u3v}")
sys.exit(min(n, 250) if n > 0 else 0)
