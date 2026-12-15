#!/usr/bin/env python3
"""Applies the single-device-class change to a libusb 1.0.30 source tree (libusb/os/windows_winusb.c).

libusb reads every device's descriptors through its parent hub. A process-isolated Windows
container that only got GUID_DEVINTERFACE_USB_DEVICE (the one class Kubernetes can pass) cannot
open the hub, so stock libusb lists nothing. With this change libusb falls back to reading the
descriptors from the device itself through WinUSB when the hub cannot be opened, and gives hubs it
cannot open placeholder descriptors. When the hub can be opened nothing changes.

  apply.py <libusb source dir>
"""
import sys

path = sys.argv[1].rstrip("/") + "/libusb/os/windows_winusb.c"
src = open(path, encoding="utf-8").read()
if "init_device_direct" in src:
    sys.exit("already applied")


def replace_once(old, new):
    global src
    if src.count(old) != 1:
        sys.exit("expected exactly one match for:\n" + old)
    src = src.replace(old, new)


# 1. Root hub that cannot be opened: speed from the device id, no port information.
replace_once(
    """	handle = CreateFileA(priv->path, GENERIC_WRITE, FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
	if (handle == INVALID_HANDLE_VALUE) {
		usbi_err(ctx, "could not open root hub %s: %s", priv->path, windows_error_str(0));
		return LIBUSB_ERROR_ACCESS;
	}
""",
    """	handle = CreateFileA(priv->path, GENERIC_WRITE, FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
	if (handle == INVALID_HANDLE_VALUE) {
		// [container] no access to the hub device class: placeholder root hub
		usbi_dbg(ctx, "could not open root hub %s: %s - using placeholder", priv->path, windows_error_str(0));
		num_ports = 0;
		if (strstr(priv->dev_id, "ROOT_HUB31") != NULL)
			speed = LIBUSB_SPEED_SUPER_PLUS;
		else if (strstr(priv->dev_id, "ROOT_HUB30") != NULL)
			speed = LIBUSB_SPEED_SUPER;
		else
			speed = LIBUSB_SPEED_HIGH;
		goto make_descriptors;
	}
""")
replace_once(
    """make_descriptors:
	CloseHandle(handle);
""",
    """make_descriptors:
	if (handle != INVALID_HANDLE_VALUE)
		CloseHandle(handle);
""")

# 2. Device whose parent hub cannot be opened: read the descriptors from the device (WinUSB).
replace_once(
    """/*
 * Populate a libusb device structure
 */
static int init_device(""",
    """/*
 * [container] Populate a device without its parent hub: descriptors come from the device itself
 * through WinUSB. Hubs get placeholder descriptors. Fails for devices that have no WinUSB driver
 * or are already open elsewhere (WinUSB allows one open handle).
 */
static bool direct_get_descriptor(WINUSB_INTERFACE_HANDLE wh, uint8_t type, uint8_t index,
	void *buf, uint16_t len, ULONG *got)
{
	WINUSB_SETUP_PACKET sp;

	sp.RequestType = LIBUSB_ENDPOINT_IN;
	sp.Request = LIBUSB_REQUEST_GET_DESCRIPTOR;
	sp.Value = (uint16_t)((type << 8) | index);
	sp.Index = 0;
	sp.Length = len;
	*got = 0;
	return WinUSBX[SUB_API_WINUSB].ControlTransfer(wh, sp, (PUCHAR)buf, len, got, NULL) != 0;
}

static int init_device_direct(struct libusb_device *dev)
{
	struct libusb_context *ctx = DEVICE_CTX(dev);
	struct winusb_device_priv *priv = usbi_get_device_priv(dev);
	WINUSB_INTERFACE_HANDLE wh;
	WINUSB_SETUP_PACKET sp;
	USB_CONFIGURATION_DESCRIPTOR cd_short;
	HANDLE fh;
	ULONG got;
	uint8_t i, num, cfg = 0, *ptr;
	int r = LIBUSB_ERROR_ACCESS;

	if (priv->apib->id == USB_API_HUB) {
		memset(&dev->device_descriptor, 0, sizeof(dev->device_descriptor));
		dev->device_descriptor.bLength = LIBUSB_DT_DEVICE_SIZE;
		dev->device_descriptor.bDescriptorType = LIBUSB_DT_DEVICE;
		dev->device_descriptor.bcdUSB = 0x0200;
		dev->device_descriptor.bDeviceClass = LIBUSB_CLASS_HUB;
		dev->device_descriptor.bMaxPacketSize0 = 0x40;
		dev->device_descriptor.bcdDevice = 0x0100;
		dev->device_descriptor.bNumConfigurations = 1;
		dev->device_address = dev->port_number;
		dev->speed = LIBUSB_SPEED_HIGH;
		return alloc_root_hub_config_desc(dev, 0, ROOT_HUB_HS_CONFIG_DESC_LENGTH, 0x0c);
	}

	if ((priv->apib->id != USB_API_WINUSBX) || (priv->sub_api != SUB_API_WINUSB) || (priv->path == NULL)
			|| (WinUSBX[SUB_API_WINUSB].Initialize == NULL))
		return LIBUSB_ERROR_ACCESS;

	fh = CreateFileA(priv->path, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
		OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OVERLAPPED, NULL);
	if (fh == INVALID_HANDLE_VALUE) {
		usbi_dbg(ctx, "direct: could not open '%s': %s", priv->dev_id, windows_error_str(0));
		return LIBUSB_ERROR_ACCESS;
	}
	if (!WinUSBX[SUB_API_WINUSB].Initialize(fh, &wh)) {
		usbi_dbg(ctx, "direct: WinUsb_Initialize failed for '%s': %s", priv->dev_id, windows_error_str(0));
		CloseHandle(fh);
		return LIBUSB_ERROR_ACCESS;
	}

	if (!direct_get_descriptor(wh, LIBUSB_DT_DEVICE, 0, &dev->device_descriptor, LIBUSB_DT_DEVICE_SIZE, &got)
			|| (got != LIBUSB_DT_DEVICE_SIZE) || (dev->device_descriptor.bDescriptorType != LIBUSB_DT_DEVICE)) {
		usbi_warn(ctx, "direct: could not read device descriptor of '%s': %s", priv->dev_id, windows_error_str(0));
		r = LIBUSB_ERROR_IO;
		goto out;
	}
	usbi_localize_device_descriptor(&dev->device_descriptor);

	sp.RequestType = LIBUSB_ENDPOINT_IN;
	sp.Request = LIBUSB_REQUEST_GET_CONFIGURATION;
	sp.Value = 0;
	sp.Index = 0;
	sp.Length = 1;
	if (!WinUSBX[SUB_API_WINUSB].ControlTransfer(wh, sp, &cfg, 1, &got, NULL) || (got != 1) || (cfg == 0))
		cfg = 1;
	priv->active_config = cfg;

	num = dev->device_descriptor.bNumConfigurations;
	priv->config_descriptor = calloc(num ? num : 1, sizeof(PUSB_CONFIGURATION_DESCRIPTOR));
	if (priv->config_descriptor == NULL) {
		r = LIBUSB_ERROR_NO_MEM;
		goto out;
	}
	for (i = 0; i < num; i++) {
		if (!direct_get_descriptor(wh, LIBUSB_DT_CONFIG, i, &cd_short, sizeof(cd_short), &got)
				|| (got != sizeof(cd_short)) || (cd_short.wTotalLength < sizeof(cd_short)))
			continue;
		// same layout as cache_config_descriptors(): the descriptor follows a request header
		ptr = malloc(USB_DESCRIPTOR_REQUEST_SIZE + cd_short.wTotalLength);
		if (ptr == NULL)
			continue;
		if (!direct_get_descriptor(wh, LIBUSB_DT_CONFIG, i, ptr + USB_DESCRIPTOR_REQUEST_SIZE,
				cd_short.wTotalLength, &got) || (got != cd_short.wTotalLength)) {
			free(ptr);
			continue;
		}
		priv->config_descriptor[i] = (PUSB_CONFIGURATION_DESCRIPTOR)(ptr + USB_DESCRIPTOR_REQUEST_SIZE);
	}

	// No hub, so no negotiated speed or bus address: derive the speed from the USB version
	if (dev->device_descriptor.bcdUSB >= 0x0310)
		dev->speed = LIBUSB_SPEED_SUPER_PLUS;
	else if (dev->device_descriptor.bcdUSB >= 0x0300)
		dev->speed = LIBUSB_SPEED_SUPER;
	else if (dev->device_descriptor.bcdUSB >= 0x0200)
		dev->speed = LIBUSB_SPEED_HIGH;
	else
		dev->speed = LIBUSB_SPEED_FULL;
	dev->device_address = dev->port_number;
	usbi_dbg(ctx, "direct: read descriptors of '%s' through WinUSB (no hub access)", priv->dev_id);
	r = LIBUSB_SUCCESS;

out:
	WinUSBX[SUB_API_WINUSB].Free(wh);
	CloseHandle(fh);
	return r;
}

/*
 * Populate a libusb device structure
 */
static int init_device(""")
replace_once(
    """		if (hub_handle == INVALID_HANDLE_VALUE) {
			usbi_warn(ctx, "could not open hub %s: %s", parent_priv->path, windows_error_str(0));
			return LIBUSB_ERROR_ACCESS;
		}
""",
    """		if (hub_handle == INVALID_HANDLE_VALUE) {
			// [container] no access to the hub device class: ask the device itself
			r = init_device_direct(dev);
			if (r) {
				usbi_dbg(ctx, "could not open hub %s and no direct access to '%s'", parent_priv->path, priv->dev_id);
				return LIBUSB_ERROR_ACCESS;
			}
			goto device_ready;
		}
""")
replace_once(
    """	r = usbi_sanitize_device(dev);
	if (r)
		return r;

	priv->initialized = true;
""",
    """device_ready:
	r = usbi_sanitize_device(dev);
	if (r)
		return r;

	priv->initialized = true;
""")
open(path, "w", encoding="utf-8", newline="\n").write(src)
print("patched", path)
