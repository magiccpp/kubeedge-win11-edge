"""Opens WinUSB devices directly (SetupAPI + CreateFile + WinUsb_Initialize), without libusb.

Shows whether a container that did not get the hub / host controller classes can still reach a
camera. For each interface GUID given (default: the lab's WinUSB GUID and the generic USB device
GUID) it lists the device paths and tries to open them and read the device descriptor.

  winusb_open.py [GUID ...]
"""
import ctypes as C
import sys
from ctypes import wintypes as W

GUIDS = sys.argv[1:] or ["8E1A0D3C-5B7F-4C62-9A41-3D2F6B7C9E10", "A5DCBF10-6530-11D2-901F-00C04FB951ED"]


class GUID(C.Structure):
    _fields_ = [("d1", W.DWORD), ("d2", W.WORD), ("d3", W.WORD), ("d4", C.c_ubyte * 8)]

    def __init__(self, s):
        super().__init__()
        C.windll.ole32.CLSIDFromString(C.c_wchar_p("{%s}" % s.strip("{}")), C.byref(self))


class IfData(C.Structure):
    _fields_ = [("cbSize", W.DWORD), ("guid", GUID), ("flags", W.DWORD), ("reserved", C.c_void_p)]


sa = C.WinDLL("setupapi", use_last_error=True)
k32 = C.WinDLL("kernel32", use_last_error=True)
wu = C.WinDLL("winusb", use_last_error=True)
sa.SetupDiGetClassDevsW.restype = C.c_void_p
sa.SetupDiGetClassDevsW.argtypes = [C.POINTER(GUID), C.c_wchar_p, C.c_void_p, W.DWORD]
sa.SetupDiEnumDeviceInterfaces.argtypes = [C.c_void_p, C.c_void_p, C.POINTER(GUID), W.DWORD, C.POINTER(IfData)]
sa.SetupDiGetDeviceInterfaceDetailW.argtypes = [C.c_void_p, C.POINTER(IfData), C.c_void_p, W.DWORD,
                                                C.POINTER(W.DWORD), C.c_void_p]
sa.SetupDiDestroyDeviceInfoList.argtypes = [C.c_void_p]
k32.CreateFileW.restype = C.c_void_p
k32.CreateFileW.argtypes = [C.c_wchar_p, W.DWORD, W.DWORD, C.c_void_p, W.DWORD, W.DWORD, C.c_void_p]
k32.CloseHandle.argtypes = [C.c_void_p]
wu.WinUsb_Initialize.argtypes = [C.c_void_p, C.POINTER(C.c_void_p)]
wu.WinUsb_GetDescriptor.argtypes = [C.c_void_p, C.c_ubyte, C.c_ubyte, W.USHORT, C.c_void_p, W.DWORD,
                                    C.POINTER(W.DWORD)]
wu.WinUsb_Free.argtypes = [C.c_void_p]
INVALID = C.c_void_p(-1).value
opened = 0
for g in GUIDS:
    guid = GUID(g)
    hdi = sa.SetupDiGetClassDevsW(C.byref(guid), None, None, 0x12)      # PRESENT | DEVICEINTERFACE
    if hdi in (None, INVALID):
        print(f"{g}: SetupDiGetClassDevs failed, error {C.get_last_error()}")
        continue
    i = 0
    while True:
        d = IfData()
        d.cbSize = C.sizeof(IfData)
        if not sa.SetupDiEnumDeviceInterfaces(hdi, None, C.byref(guid), i, C.byref(d)):
            break
        i += 1
        need = W.DWORD()
        sa.SetupDiGetDeviceInterfaceDetailW(hdi, C.byref(d), None, 0, C.byref(need), None)
        buf = C.create_string_buffer(need.value)
        C.cast(buf, C.POINTER(W.DWORD))[0] = 8 if C.sizeof(C.c_void_p) == 8 else 6
        if not sa.SetupDiGetDeviceInterfaceDetailW(hdi, C.byref(d), buf, need, None, None):
            print(f"{g}: detail failed, error {C.get_last_error()}")
            continue
        path = C.wstring_at(C.addressof(buf) + 4)
        h = k32.CreateFileW(path, 0xC0000000, 3, None, 3, 0x40000080, None)   # RW, share RW, OVERLAPPED
        if h in (None, INVALID):
            print(f"  {path}\n     CreateFile error {C.get_last_error()}")
            continue
        wh = C.c_void_p()
        if not wu.WinUsb_Initialize(h, C.byref(wh)):
            print(f"  {path}\n     CreateFile ok, WinUsb_Initialize error {C.get_last_error()}")
            k32.CloseHandle(h)
            continue
        dd = (C.c_ubyte * 18)()
        n = W.DWORD()
        ok = wu.WinUsb_GetDescriptor(wh, 1, 0, 0, dd, 18, C.byref(n))
        ids = "%04x:%04x" % (dd[8] | dd[9] << 8, dd[10] | dd[11] << 8) if ok else "descriptor error %d" % C.get_last_error()
        print(f"  {path}\n     OPEN OK via WinUSB, device {ids}")
        opened += 1
        wu.WinUsb_Free(wh)
        k32.CloseHandle(h)
    print(f"{g}: {i} interface(s)")
    sa.SetupDiDestroyDeviceInfoList(hdi)
print(f"opened: {opened}")
