// containerd-shim-devices: a thin wrapper around containerd-shim-runhcs-v1.exe that lets a
// Kubernetes device plugin give a Windows container MORE THAN ONE device interface class.
//
// Why: the kubelet merges the device specs of a container by ContainerPath, and containerd's
// Windows CRI rejects a non-empty ContainerPath ("unexpected ContainerPath ..., must be empty").
// So of everything a device plugin returns in Devices, exactly one class reaches the OCI spec.
// A USB camera read through libusb needs three (USB device, hub, host controller).
// containerd 1.7's base_runtime_spec is no way out on Windows either: it adds linux.cgroupsPath
// to the spec and hcsshim then treats the container as LCOW ("MountLCOWLayers cannot be called
// for process-isolated containers").
//
// How: environment variables are not merged away. The device plugin sets
//
//	ACCEL_<KIND>_DEVICE_CLASSES=<GUID>[,<GUID>...]
//
// on the container. containerd writes the OCI spec (config.json) into the bundle directory and
// then runs the shim binary with "start" in that directory. This wrapper is configured as the
// runtime handler's runtime_path: on "start" it adds the classes from those variables to
// windows.devices in config.json, then runs the real shim with the same arguments and standard
// handles. The long-lived shim process is the real one; the wrapper exits with it.
// Containers without such a variable (the pause sandbox, ordinary pods) are left untouched.
//
// This is the same idea as nvidia-container-runtime wrapping runc on Linux.
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const (
	realShim = "containerd-shim-runhcs-v1.exe"
	logFile  = `C:\var\log\containerd\device-shim.log`
)

var (
	envRe  = regexp.MustCompile(`^ACCEL_[A-Z0-9]+_DEVICE_CLASSES=(.*)$`)
	guidRe = regexp.MustCompile(`^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$`)
)

func logf(format string, a ...any) {
	f, err := os.OpenFile(logFile, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	fmt.Fprintf(f, "%s %s\n", time.Now().Format("2006-01-02 15:04:05"), fmt.Sprintf(format, a...))
}

// patchSpec adds the requested device classes to config.json in dir. It returns the classes added.
func patchSpec(dir string) ([]string, error) {
	path := filepath.Join(dir, "config.json")
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var spec map[string]any
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber() // keep 64-bit numbers exactly as they are
	if err := dec.Decode(&spec); err != nil {
		return nil, err
	}
	proc, _ := spec["process"].(map[string]any)
	envs, _ := proc["env"].([]any)
	var want []string
	for _, e := range envs {
		s, _ := e.(string)
		if m := envRe.FindStringSubmatch(s); m != nil {
			for _, g := range strings.Split(m[1], ",") {
				if g = strings.Trim(strings.TrimSpace(g), "{}"); guidRe.MatchString(g) {
					want = append(want, strings.ToUpper(g))
				} else if g != "" {
					logf("ignoring %q in %s: not a GUID", g, s)
				}
			}
		}
	}
	if len(want) == 0 {
		return nil, nil
	}
	win, _ := spec["windows"].(map[string]any)
	if win == nil {
		return nil, fmt.Errorf("spec has no windows section")
	}
	devs, _ := win["devices"].([]any)
	have := map[string]bool{}
	for _, d := range devs {
		if m, ok := d.(map[string]any); ok {
			if t, _ := m["idType"].(string); t == "class" {
				id, _ := m["id"].(string)
				have[strings.ToUpper(id)] = true
			}
		}
	}
	var added []string
	for _, g := range want {
		if !have[g] {
			have[g] = true
			devs = append(devs, map[string]any{"id": g, "idType": "class"})
			added = append(added, g)
		}
	}
	if len(added) == 0 {
		return nil, nil
	}
	win["devices"] = devs
	out, err := json.Marshal(spec)
	if err != nil {
		return nil, err
	}
	tmp := path + ".devshim"
	if err := os.WriteFile(tmp, out, 0o666); err != nil {
		return nil, err
	}
	return added, os.Rename(tmp, path)
}

func main() {
	self, err := os.Executable()
	if err != nil {
		fmt.Fprintln(os.Stderr, "device-shim:", err)
		os.Exit(1)
	}
	// "start" is the action that precedes task creation; containerd runs it in the bundle directory.
	for _, a := range os.Args[1:] {
		if a == "start" {
			dir, _ := os.Getwd()
			added, err := patchSpec(dir)
			switch {
			case err != nil:
				// do not block the container: the real shim will report anything fatal itself
				logf("%s: spec not patched: %v", filepath.Base(dir), err)
			case len(added) > 0:
				logf("%s: added device classes %v", filepath.Base(dir), added)
			}
			break
		}
	}
	cmd := exec.Command(filepath.Join(filepath.Dir(self), realShim), os.Args[1:]...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		if ee, ok := err.(*exec.ExitError); ok {
			os.Exit(ee.ExitCode())
		}
		fmt.Fprintln(os.Stderr, "device-shim:", err)
		os.Exit(1)
	}
}
