"""Leak check for libusb enumeration: repeats get_device_list and init/exit, prints handle count and
private memory of this process. The single-device-class change in libusb only runs during enumeration.

  usb_enum_stress.py [enumerations=20000] [init_exit_cycles=2000]
"""
import ctypes as C
import os
import sys
import time
from ctypes import wintypes as W

for d in (os.environ.get("ARAVIS_DIR"), r"C:\aravis\bin"):
    if d and os.path.isdir(d):
        os.add_dll_directory(d)
usb = C.CDLL("libusb-1.0.dll")
k32 = C.WinDLL("kernel32")
psapi = C.WinDLL("psapi")
P = C.c_void_p
usb.libusb_init.argtypes = [C.POINTER(P)]
usb.libusb_exit.argtypes = [P]
usb.libusb_get_device_list.argtypes = [P, C.POINTER(C.POINTER(P))]
usb.libusb_get_device_list.restype = C.c_ssize_t
usb.libusb_free_device_list.argtypes = [C.POINTER(P), C.c_int]
k32.GetCurrentProcess.restype = W.HANDLE


class PMC(C.Structure):
    _fields_ = [("cb", W.DWORD), ("PageFaultCount", W.DWORD)] + [(n, C.c_size_t) for n in (
        "PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage", "QuotaPagedPoolUsage",
        "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage", "PagefileUsage", "PeakPagefileUsage", "PrivateUsage")]


def state():
    h = W.DWORD()
    k32.GetProcessHandleCount(W.HANDLE(k32.GetCurrentProcess()), C.byref(h))
    m = PMC()
    m.cb = C.sizeof(PMC)
    psapi.GetProcessMemoryInfo(W.HANDLE(k32.GetCurrentProcess()), C.byref(m), m.cb)
    return h.value, m.PrivateUsage / 1048576


def enum(ctx):
    lst = C.POINTER(P)()
    n = usb.libusb_get_device_list(ctx, C.byref(lst))
    if n >= 0:
        usb.libusb_free_device_list(lst, 1)
    return n


n1 = int(sys.argv[1]) if len(sys.argv) > 1 else 20000
n2 = int(sys.argv[2]) if len(sys.argv) > 2 else 2000
ctx = P()
usb.libusb_init(C.byref(ctx))
t = time.time()
for i in range(n1 + 1):
    n = enum(ctx)
    if i % (n1 // 5 or 1) == 0:
        print("same context  %6d enumerations: devices=%d handles=%d private=%.1f MB" % ((i, n) + state()), flush=True)
usb.libusb_exit(ctx)
print("  %.0f enumerations/s" % (n1 / (time.time() - t)))
for i in range(n2 + 1):
    ctx = P()
    usb.libusb_init(C.byref(ctx))
    n = enum(ctx)
    usb.libusb_exit(ctx)
    if i % (n2 // 5 or 1) == 0:
        print("init/exit     %6d cycles: devices=%d handles=%d private=%.1f MB" % ((i, n) + state()), flush=True)
