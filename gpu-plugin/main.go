// win-accel-device-plugin: a minimal Kubernetes device plugin for Windows nodes
// that exposes Intel accelerators to *process-isolated* Windows containers.
//
// Three extended resources are advertised (each only when a matching device exists):
//
//   microsoft.com/directx  display adapters with a real GPU driver (e.g. Intel Arc iGPU)
//   intel.com/npu          neural processing units (e.g. "Intel(R) AI Boost")
//   usb3vision.org/camera  USB3 Vision cameras (for Aravis / libusb in the container)
//
// When a container requests a resource, Allocate() returns Windows device
// *interface class* GUIDs ("class://<GUID>"). containerd's CRI turns them into OCI
// Windows devices and hcsshim assigns every device of that class to the container
// (the same mechanism as `docker run --device class/<GUID>`).
//
//   GPU: 5B45201D-F2F2-4F3B-85BB-30FF1F953599  GUID_DEVINTERFACE_DISPLAY_ADAPTER (documented by Microsoft)
//   NPU: not documented for containers. NPUs use the Microsoft Compute Driver Model
//        (MCDM); the default below is the DirectX adapter class plus the MCDM
//        compute-device class. UNTESTED on real hardware - override with -npu-classes.
//
//   USB3 Vision cameras (usb3vision.org/camera): libusb (Aravis) needs more than the camera itself.
//        It walks host controllers -> hubs -> devices and reads every descriptor through the
//        *hub*, so a container that only gets the USB device class sees nothing (measured: 0
//        devices; with the hub class all host USB devices). Three classes are needed:
//          A5DCBF10-6530-11D2-901F-00C04FB951ED  GUID_DEVINTERFACE_USB_DEVICE
//          F18A0E88-C30C-11D0-8815-00A0C906BED8  GUID_DEVINTERFACE_USB_HUB
//          3ABF6F2D-71C4-462A-8A92-1E6861E6AF27  GUID_DEVINTERFACE_USB_HOST_CONTROLLER
//        plus the WinUSB interface GUID that installer/winusb-bind.ps1 gives the camera.
//        Kubernetes delivers only one class per container (see Allocate); the others need the
//        runtime handler from installer/device-runtime.ps1 on the node and, on KubeEdge, the pod
//        annotation io.kubernetes.cri.untrusted-workload: "true". Opening the camera needs the
//        WinUSB driver on the host. Note: the classes expose ALL USB devices of the node.
//
// Accelerators are shareable, so every device is exposed as N slots; a USB camera is exclusive (1).
package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	pluginapi "k8s.io/kubelet/pkg/apis/deviceplugin/v1beta1"
)

var (
	slots      = flag.Int("slots", 8, "how many containers may share one device")
	pluginDir  = flag.String("plugin-dir", `C:\var\lib\kubelet\device-plugins`, "kubelet device-plugin directory")
	gpuRes     = flag.String("gpu-resource", "microsoft.com/directx", "resource name for GPUs (empty = off)")
	gpuMatch   = flag.String("gpu-match", "", "only GPUs whose name contains this text (e.g. Intel)")
	gpuClasses = flag.String("gpu-classes", "5B45201D-F2F2-4F3B-85BB-30FF1F953599", "device interface class GUID(s) passed to the container for a GPU")
	npuRes     = flag.String("npu-resource", "intel.com/npu", "resource name for NPUs (empty = off)")
	npuMatch   = flag.String("npu-match", "AI Boost,NPU,Neural", "comma list; a PnP device whose name contains one of these as a whole word is an NPU")
	npuClasses = flag.String("npu-classes", "5B45201D-F2F2-4F3B-85BB-30FF1F953599,1024E4C9-47C9-48D3-B4A8-F9DF78523B53", "device interface class GUID(s) for an NPU (untested default). All but the first need the device-shim runtime handler")
	usbRes     = flag.String("usb-resource", "usb3vision.org/camera", "resource name for USB3 Vision cameras (empty = off)")
	usbClasses = flag.String("usb-classes", "A5DCBF10-6530-11D2-901F-00C04FB951ED,F18A0E88-C30C-11D0-8815-00A0C906BED8", "device interface class GUIDs for a USB camera: USB device and hub are what libusb needs (measured with a Basler acA2500-14uc; host controller and the WinUSB GUID of winusb-bind.ps1 are not needed). All but the first need the device-shim runtime handler")
	usbVendors = flag.String("usb-vendors", "2676,1E10,1AB2,1409,2BA2,2BDF,199E,164C,14FB,2825,20F7", "USB vendor IDs (hex) treated as machine-vision cameras, besides every device with a USB3 Vision interface (class EFh/05h)")
	usbMatch   = flag.String("usb-match", "", "extra comma list of instance-id fragments that count as a camera (e.g. VID_1234&PID_5678)")
	usbFake    = flag.Bool("fake-usb", false, "TEST: advertise one USB camera even if none is present (lets a pod start to probe USB visibility)")
	allowBasic = flag.Bool("allow-basic-display", false, "TEST: also advertise adapters without a GPU driver (Microsoft Basic Display Adapter)")
	fakeNPU    = flag.Bool("fake-npu", false, "TEST: advertise one NPU even if none is present (pipeline test on VMs)")
)

func ps(script string) []string {
	out, err := exec.Command("powershell", "-NoProfile", "-Command", script).Output()
	if err != nil {
		log.Printf("query failed: %v", err)
		return nil
	}
	var res []string
	for _, l := range strings.Split(strings.ReplaceAll(string(out), "\r", ""), "\n") {
		if l = strings.TrimSpace(l); l != "" {
			res = append(res, l)
		}
	}
	return res
}

func listGPUs() []string {
	var res []string
	for _, n := range ps("Get-CimInstance Win32_VideoController | ForEach-Object { $_.Name }") {
		basic := strings.Contains(n, "Basic Display") || strings.Contains(n, "Basic Render")
		if basic && !*allowBasic {
			continue
		}
		if *gpuMatch != "" && !strings.Contains(strings.ToLower(n), strings.ToLower(*gpuMatch)) {
			continue
		}
		res = append(res, n)
	}
	return res
}

func listNPUs() []string {
	var res []string
	// Present PnP devices; NPUs sit in the ComputeAccelerator setup class on current drivers.
	for _, l := range ps("Get-CimInstance Win32_PnPEntity | Where-Object { $_.Present -ne $false } | ForEach-Object { [string]$_.PNPClass + '|' + $_.Name }") {
		p := strings.SplitN(l, "|", 2)
		if len(p) != 2 {
			continue
		}
		hit := strings.EqualFold(p[0], "ComputeAccelerator")
		for _, m := range strings.Split(*npuMatch, ",") {
			// whole-word match: "NPU" must not hit "USB Input Device"
			if m = strings.TrimSpace(m); m != "" {
				if re, err := regexp.Compile(`(?i)\b` + regexp.QuoteMeta(m) + `\b`); err == nil && re.MatchString(p[1]) {
					hit = true
				}
			}
		}
		if hit {
			res = append(res, p[1])
		}
	}
	if len(res) == 0 && *fakeNPU {
		res = append(res, "fake NPU (pipeline test)")
	}
	return res
}

// hostGPUDrivers describes the host's display adapters for the container, one entry per adapter:
// "<class key index>|<name>|<OpenCLDriverName>|<DriverStorePathForComputeRuntime>", joined with ";".
// A process-isolated container gets the adapters and the host driver store
// (System32\HostDriverStore), but not the adapters' registry keys. Intel's OpenCL runtime reads
// its key (by index) and reports no device without it, so the container entrypoint recreates it.
func hostGPUDrivers() string {
	return strings.Join(ps(`Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue | ForEach-Object { $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue; if ($p.DriverDesc -and $p.OpenCLDriverName) { $_.PSChildName + '|' + $p.DriverDesc + '|' + $p.OpenCLDriverName + '|' + $p.DriverStorePathForComputeRuntime } }`), ";")
}

// usbCam is a present USB camera: "name [instance id] driver=<service>" plus its WinUSB interface GUIDs.
type usbCam struct {
	name  string
	guids []string
}

var (
	usbMu   sync.Mutex
	usbCams []usbCam
)

// winusbBindGUID is the device interface GUID installer/winusb-bind.ps1 gives a camera.
const winusbBindGUID = "8E1A0D3C-5B7F-4C62-9A41-3D2F6B7C9E10"

// listUSBCams finds present USB3 Vision cameras. A camera is a USB device that has a USB3 Vision
// interface (compatible id USB\Class_EF&SubClass_05 on the device or on a child interface), or that
// was bound to WinUSB by winusb-bind.ps1 (a camera rebound as a whole loses its child interfaces),
// or whose vendor id is in -usb-vendors, or that matches -usb-match.
func listUSBCams() []string {
	var pats []string
	for _, v := range split(*usbVendors) {
		pats = append(pats, "VID_"+strings.ToUpper(v))
	}
	pats = append(pats, split(strings.ToUpper(*usbMatch))...)
	script := `$pat = '` + strings.Join(pats, "|") + `'.Split('|') | Where-Object { $_ }
$u3v = @{}
Get-CimInstance Win32_PnPEntity | Where-Object { $_.Present -ne $false -and $_.PNPDeviceID -like 'USB\VID_*' } | ForEach-Object {
  $id = $_.PNPDeviceID; $hit = ($_.CompatibleID -join ' ') -match 'Class_EF&SubClass_05'
  if ($hit -and $id -match '&MI_') { $u3v[($id -replace '&MI_[0-9A-F]+\\.*$','')] = 1; return }   # child interface: remember the parent
  if (-not $hit) { foreach ($p in $pat) { if ($id.ToUpper().Contains($p)) { $hit = $true } } }
  if ($id -notmatch '&MI_') { $all += @([pscustomobject]@{ id = $id; name = $_.Name; svc = $_.Service; hit = $hit }) }
}
foreach ($d in $all) {
  if (-not $d.hit) { foreach ($k in $u3v.Keys) { if ($d.id.StartsWith($k + '\')) { $d.hit = $true } } }
  $g = (Get-ItemProperty ('HKLM:\SYSTEM\CurrentControlSet\Enum\' + $d.id + '\Device Parameters') -ErrorAction SilentlyContinue)
  $guids = @($g.DeviceInterfaceGUIDs) + @($g.DeviceInterfaceGUID) | Where-Object { $_ } | ForEach-Object { $_.Trim('{}').ToUpper() }
  if ($guids -contains '` + winusbBindGUID + `') { $d.hit = $true }   # bound by winusb-bind.ps1
  if ($d.hit) {
    $d.name + ' [' + $d.id + '] driver=' + $d.svc + '|' + ($guids -join ',')
  }
}`
	var cams []usbCam
	var names []string
	for _, l := range ps(script) {
		p := strings.SplitN(l, "|", 2)
		c := usbCam{name: p[0]}
		if len(p) == 2 {
			c.guids = split(p[1])
		}
		cams = append(cams, c)
		names = append(names, c.name)
	}
	if len(cams) == 0 && *usbFake {
		cams = append(cams, usbCam{name: "fake USB camera (visibility test)"})
		names = append(names, cams[0].name)
	}
	usbMu.Lock()
	usbCams = cams
	usbMu.Unlock()
	return names
}

// usbExtraClasses returns the WinUSB device interface GUIDs of all present cameras.
func usbExtraClasses() []string {
	usbMu.Lock()
	defer usbMu.Unlock()
	var r []string
	for _, c := range usbCams {
		r = append(r, c.guids...)
	}
	return r
}

type plugin struct {
	slots    int
	pluginapi.UnimplementedDevicePluginServer
	resource string
	kind     string // "gpu" or "npu"; used for env var names
	classes  []string
	list     func() []string
	mu       sync.Mutex
	devs     []string
}

func (p *plugin) refresh() []*pluginapi.Device {
	names := p.list()
	p.mu.Lock()
	p.devs = names
	p.mu.Unlock()
	var d []*pluginapi.Device
	for i := range names {
		for s := 0; s < p.slots; s++ {
			d = append(d, &pluginapi.Device{ID: fmt.Sprintf("%s%d-%d", p.kind, i, s), Health: pluginapi.Healthy})
		}
	}
	return d
}

func (p *plugin) GetDevicePluginOptions(context.Context, *pluginapi.Empty) (*pluginapi.DevicePluginOptions, error) {
	return &pluginapi.DevicePluginOptions{}, nil
}

func (p *plugin) ListAndWatch(_ *pluginapi.Empty, s pluginapi.DevicePlugin_ListAndWatchServer) error {
	for {
		if err := s.Send(&pluginapi.ListAndWatchResponse{Devices: p.refresh()}); err != nil {
			return err
		}
		select {
		case <-s.Context().Done():
			return nil
		case <-time.After(60 * time.Second):
		}
	}
}

func (p *plugin) Allocate(_ context.Context, r *pluginapi.AllocateRequest) (*pluginapi.AllocateResponse, error) {
	resp := &pluginapi.AllocateResponse{}
	for _, cr := range r.ContainerRequests {
		name := ""
		if len(cr.DevicesIDs) > 0 {
			var idx int
			fmt.Sscanf(strings.TrimPrefix(cr.DevicesIDs[0], p.kind), "%d-", &idx)
			p.mu.Lock()
			if idx < len(p.devs) {
				name = p.devs[idx]
			}
			p.mu.Unlock()
		}
		car := &pluginapi.ContainerAllocateResponse{Envs: map[string]string{
			"ACCEL_" + strings.ToUpper(p.kind) + "_ALLOCATED": "1",
			"ACCEL_" + strings.ToUpper(p.kind) + "_NAME":      name,
		}}
		if p.kind == "gpu" {
			car.Envs["ACCEL_GPU_DRIVERS"] = hostGPUDrivers()
		}
		// Only ONE device spec reaches the container: the kubelet merges specs with the same
		// ContainerPath and containerd's Windows CRI rejects a non-empty one ("unexpected
		// ContainerPath ..., must be empty"). So the first class goes the normal way and the full
		// list also travels in an environment variable, which the runtime handler from
		// installer/device-runtime.ps1 (device-shim) turns into devices in the OCI spec.
		car.Envs["ACCEL_"+strings.ToUpper(p.kind)+"_DEVICE_CLASSES"] = strings.Join(p.classes, ",")
		classes := p.classes
		if len(classes) > 1 {
			classes = classes[:1]
		}
		if p.kind == "usb" {
			car.Envs["ACCEL_USB_INTERFACE_GUIDS"] = strings.Join(usbExtraClasses(), ",")
		}
		for _, c := range classes {
			car.Devices = append(car.Devices, &pluginapi.DeviceSpec{HostPath: "class://" + c})
		}
		log.Printf("[%s] Allocate %v -> device %v, env classes %v (%s)", p.resource, cr.DevicesIDs, classes, p.classes, name)
		resp.ContainerResponses = append(resp.ContainerResponses, car)
	}
	return resp, nil
}

func (p *plugin) GetPreferredAllocation(context.Context, *pluginapi.PreferredAllocationRequest) (*pluginapi.PreferredAllocationResponse, error) {
	return &pluginapi.PreferredAllocationResponse{}, nil
}

func (p *plugin) PreStartContainer(context.Context, *pluginapi.PreStartContainerRequest) (*pluginapi.PreStartContainerResponse, error) {
	return &pluginapi.PreStartContainerResponse{}, nil
}

func unixDial(ctx context.Context, addr string) (net.Conn, error) {
	return (&net.Dialer{}).DialContext(ctx, "unix", addr)
}

// serve runs one resource until the kubelet socket is replaced (edgecore restart).
func (p *plugin) serve() error {
	kubeletSock := filepath.Join(*pluginDir, "kubelet.sock")
	sockName := strings.NewReplacer("/", "-", ".", "-").Replace(p.resource) + ".sock"
	sock := filepath.Join(*pluginDir, sockName)
	st, err := os.Stat(kubeletSock)
	if err != nil {
		return fmt.Errorf("kubelet socket not ready: %w", err)
	}
	_ = os.Remove(sock)
	lis, err := net.Listen("unix", sock)
	if err != nil {
		return err
	}
	srv := grpc.NewServer()
	pluginapi.RegisterDevicePluginServer(srv, p)
	go func() { _ = srv.Serve(lis) }()
	defer srv.Stop()

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	conn, err := grpc.NewClient("passthrough:///"+kubeletSock,
		grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(unixDial))
	if err != nil {
		return err
	}
	defer conn.Close()
	if _, err = pluginapi.NewRegistrationClient(conn).Register(ctx, &pluginapi.RegisterRequest{
		Version: pluginapi.Version, Endpoint: sockName, ResourceName: p.resource,
	}); err != nil {
		return fmt.Errorf("register: %w", err)
	}
	log.Printf("[%s] registered; devices now: %q x %d slots", p.resource, p.list(), p.slots)
	for {
		time.Sleep(5 * time.Second)
		st2, err := os.Stat(kubeletSock)
		if err != nil || !st2.ModTime().Equal(st.ModTime()) {
			return fmt.Errorf("kubelet socket changed, re-registering")
		}
		if _, err := os.Stat(sock); err != nil {
			return fmt.Errorf("plugin socket removed, re-registering")
		}
	}
}

func split(s string) []string {
	var r []string
	for _, x := range strings.Split(s, ",") {
		if x = strings.TrimSpace(x); x != "" {
			r = append(r, x)
		}
	}
	return r
}

func main() {
	flag.Parse()
	var plugins []*plugin
	if *gpuRes != "" {
		plugins = append(plugins, &plugin{slots: *slots, resource: *gpuRes, kind: "gpu", classes: split(*gpuClasses), list: listGPUs})
	}
	if *npuRes != "" {
		plugins = append(plugins, &plugin{slots: *slots, resource: *npuRes, kind: "npu", classes: split(*npuClasses), list: listNPUs})
	}
	if *usbRes != "" {
		plugins = append(plugins, &plugin{slots: 1, resource: *usbRes, kind: "usb", classes: split(*usbClasses), list: listUSBCams})
	}
	var wg sync.WaitGroup
	for _, p := range plugins {
		wg.Add(1)
		go func(p *plugin) {
			defer wg.Done()
			for {
				if err := p.serve(); err != nil {
					log.Printf("[%s] %v", p.resource, err)
				}
				time.Sleep(5 * time.Second)
			}
		}(p)
	}
	wg.Wait()
}
