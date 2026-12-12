"""Prints private commit (MB) of this process at each stage of what gvsim does. Windows only."""
import ctypes, ctypes.wintypes as w, os, sys
class PMC(ctypes.Structure):
    _fields_ = [("cb", w.DWORD), ("PageFaultCount", w.DWORD)] + [(n, ctypes.c_size_t) for n in (
        "PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage", "QuotaPagedPoolUsage",
        "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage", "PagefileUsage", "PeakPagefileUsage", "PrivateUsage")]
k32 = ctypes.WinDLL("kernel32"); psapi = ctypes.WinDLL("psapi")
k32.GetCurrentProcess.restype = w.HANDLE
psapi.GetProcessMemoryInfo.argtypes = [w.HANDLE, ctypes.c_void_p, w.DWORD]
def mem(tag):
    p = PMC(); p.cb = ctypes.sizeof(p); psapi.GetProcessMemoryInfo(k32.GetCurrentProcess(), ctypes.byref(p), p.cb)
    print(f"{tag:<34} private={p.PrivateUsage/2**20:7.1f} MB  peak_commit={p.PeakPagefileUsage/2**20:7.1f} MB  ws={p.WorkingSetSize/2**20:6.1f} MB", flush=True)
print("cpus", os.cpu_count(), "OPENBLAS_NUM_THREADS", os.environ.get("OPENBLAS_NUM_THREADS"))
mem("python started")
import numpy as np
mem(f"numpy {np.__version__} imported")
sys.path.insert(0, sys.argv[1]); sys.argv = ["gvsim"]
import gvsim
mem("gvsim imported")
src = gvsim.ImageSource(None)
for i in range(30):
    d = src.frame(1280, 1024, 0, 0, gvsim.PIXEL_BY_NAME["Mono8"], i, 0, (1280, 1024), 1.0)
mem("30 frames generated (1280x1024)")
ring = {}
for i in range(9):   # resend ring: 9 frames kept as ~960 packets each
    d = bytes(src.frame(1280, 1024, 0, 0, gvsim.PIXEL_BY_NAME["Mono8"], i, 0, (1280, 1024), 1.0))
    mv = memoryview(d); ring[i] = [b"\0" * 8 + mv[o:o + 1364] for o in range(0, len(d), 1364)]
mem("resend ring of 9 frames")
