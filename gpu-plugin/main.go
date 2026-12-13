// win-accel-device-plugin: a minimal Kubernetes device plugin for Windows nodes
// that exposes Intel accelerators to *process-isolated* Windows containers.
//
// Two extended resources are advertised (each only when a matching device exists):
//
//   microsoft.com/directx  display adapters with a real GPU driver (e.g. Intel Arc iGPU)
//   intel.com/npu          neural processing units (e.g. "Intel(R) AI Boost")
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
// Accelerators are shareable, so every device is exposed as N slots.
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
	npuClasses = flag.String("npu-classes", "5B45201D-F2F2-4F3B-85BB-30FF1F953599,1024E4C9-47C9-48D3-B4A8-F9DF78523B53", "device interface class GUID(s) passed to the container for an NPU (untested default)")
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

type plugin struct {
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
		for s := 0; s < *slots; s++ {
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
		for _, c := range p.classes {
			car.Devices = append(car.Devices, &pluginapi.DeviceSpec{HostPath: "class://" + c})
		}
		log.Printf("[%s] Allocate %v -> classes %v (%s)", p.resource, cr.DevicesIDs, p.classes, name)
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
	log.Printf("[%s] registered; devices now: %q x %d slots", p.resource, p.list(), *slots)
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
		plugins = append(plugins, &plugin{resource: *gpuRes, kind: "gpu", classes: split(*gpuClasses), list: listGPUs})
	}
	if *npuRes != "" {
		plugins = append(plugins, &plugin{resource: *npuRes, kind: "npu", classes: split(*npuClasses), list: listNPUs})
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
