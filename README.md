# KubeEdge 1.23 edge node on Windows 11 — process-isolated containers, OVMS, GigE camera pipeline

A working lab that runs a **Windows 11 KubeEdge edge node** managed from a Linux control plane, with
everything on the edge running as **process-isolated Windows containers** (Server Core base):

- **Cloud:** minikube (Kubernetes 1.32) + KubeEdge CloudCore v1.23.1 on a Linux host
- **Edge:** Windows 11 (build 26100) with containerd 1.7.36, nerdctl, crictl and EdgeCore v1.23.1
- **Workloads:** OpenVINO Model Server (native Windows build), a GigE Vision camera simulator,
  an Aravis grabber that sends frames to OVMS, and a small HTTP test app
- **GPU:** a device plugin that gives containers the node's GPU; OVMS inference on an Intel iGPU is verified
- **Identity (optional):** the node certificate comes from SPIRE after TPM 2.0 attestation instead of a shared join token

It documents what had to be done, the problems that are not in any manual, and measured numbers for
upgrade, offline operation (no control-plane access), stability, CPU and RAM.

```
 Linux host (192.168.4.51)                         Windows 11 edge node (win11-edge)
 ┌──────────────────────────────┐   websocket      ┌───────────────────────────────────────────┐
 │ minikube: K8s 1.32           │   :10000-10004   │ EdgeCore 1.23.1 ── containerd 1.7.36      │
 │   CloudCore 1.23.1           │ ◄──────────────► │   (runhcs-wcow-process, CNI nat)          │
 │ registry:2  :5005 (images)   │                  │                                           │
 │ crane (builds Windows images)│                  │  camsim ─GigE Vision─► camgrab ─REST─► ovms│
 └──────────────────────────────┘                  │  (gvsim)              (Aravis)    (hostPort│
                                                   │                                    8000)  │
                                                   └───────────────────────────────────────────┘
```

In this lab the Windows 11 node is a KVM guest on the same Linux host; a physical Windows 11 PC works
the same way (skip the VM section).

## Requirements

| Where | What |
|---|---|
| Linux host | Docker, minikube v1.35, kubectl; for the VM also KVM/libvirt, `virt-install`, `swtpm`, OVMF, `xorriso` |
| Edge node | **Windows 11 build 26100, fully patched** (the lab ran 26100.9457). Windows 10 22H2 cannot run Server Core in process isolation |
| Network | Edge → host ports 10000–10004 (CloudCore) and 5005 (registry) |

Replace `192.168.4.51` (the Linux host) everywhere with your own address.
The scripts expect this repository's content under `~/kubeedge` on the Linux host
(`nuc2/*` and `vm/vmrun.sh` copied to the top of that directory, `vm/ps` as `~/kubeedge/ps`).

## Setup

### 1. Cloud side (Linux host)

```bash
bash 01-cloud.sh          # minikube profile "kubeedge", keadm init, prints the join token
docker run -d --name ke-registry --restart=always -p 5005:5000 \
  -v ke-registry:/var/lib/registry -v $PWD/registry-config.yml:/etc/docker/registry/config.yml registry:2
```

`registry-config.yml` allows foreign-layer URLs, which Windows base images need.
If the cluster also has Linux-only DaemonSets (KubeEdge installs `edge-eclipse-mosquitto`), give them
`nodeSelector: kubernetes.io/os=linux`.

### 2. Images, built on Linux without a Windows builder

Windows images are assembled with [`crane`](https://github.com/google/go-containerregistry): copy the base,
append one layer, set entrypoint/env.

```bash
# base image: a single-manifest copy whose revision is <= the host's
crane copy --insecure --allow-nondistributable-artifacts \
  mcr.microsoft.com/windows/servercore@<digest of 10.0.26100.7462> localhost:5005/servercore:26100.7462
bash 04-images-ltsc2025.sh                 # also copies pause:3.10 (ltsc2022 variant) for the sandbox
bash 07-build-images.sh servercore:26100.7462   # edgeapp:v1, edgeapp:v2, ovms:2026.5.1
bash cam/fetch-deps.sh                     # Windows Python 3.12 + numpy, Aravis 0.8.33 + deps from MSYS2
bash cam/build.sh servercore:26100.7462    # camsim:v1, camgrab:v1
bash gpu-plugin/build.sh                   # win-accel-device-plugin.exe (optional)
```

`07-build-images.sh` expects `ovms/ovms_windows.zip` (OVMS v2026.5.1 Windows release), the models under
`ovms/layer/models/<name>/1/`, and the Visual C++ runtime DLLs in `ovms/extra-dll/` (taken from the
`msvc-runtime` wheel, see gotchas).

### 3. Windows 11 node

**As a KVM guest** (optional): put a Windows 11 ISO at `~/kubeedge/win11vm/win11-ltsc-eval.iso`, then
`bash vm/10-make-vm.sh`. It builds a config ISO with `autounattend.xml` (UEFI, TPM 2.0 via swtpm,
generated admin password), installs OpenSSH Server and enables the *Containers* feature.
Hyper-V is deliberately **not** enabled. After that, `vmrun.sh ps/<script>.ps1` runs any script in the VM.
Install all Windows updates before continuing (`ps/wu-task.ps1` does the cumulative update).

**Install the edge node** — one script, driven by a JSON file:

```powershell
# as administrator; token from "keadm gettoken" on the cloud side goes to cloud.token or cloud.tokenFile
powershell -ExecutionPolicy Bypass -File .\install-edge.ps1 -ConfigPath .\edge-config.json
powershell -ExecutionPolicy Bypass -File .\uninstall-edge.ps1      # removes everything again
```

`installer/edge-config.json`:

| Key | Meaning |
|---|---|
| `cloud.server`, `cloud.websocketPort`, `cloud.token` / `tokenFile` | CloudCore address and join token |
| `node.name`, `node.labels` | Node name and labels |
| `versions.*` | KubeEdge, containerd, nerdctl, crictl, CNI plugin versions |
| `payloadDir`, `allowDownload` | Offline artifacts directory, or download from GitHub releases |
| `registry.insecure`, `registry.sandboxImage` | HTTP registries and the pause image |
| `cni.subnet`, `cni.gateway` | Pod network. **Keep it outside 172.16.0.0/12** |
| `edgecore.enableEdgeStream`, `edgecore.runtimeRequestTimeout` | `kubectl logs/exec`, and the container start timeout |
| `devicePlugin.enabled`, `devicePlugin.args` | Optional GPU/NPU device plugin |

The script enables the Containers feature (exit code 3010 = reboot and run again), installs containerd
with `runhcs-wcow-process` as default runtime, the `nat` CNI plugin, crictl/nerdctl, runs `keadm join`,
and registers EdgeCore as a service depending on containerd. To re-join with the same node name, run
`kubectl delete node <name>` first.

### 4. Workloads

```bash
kubectl apply -f k8s/edgeapp.yaml -f k8s/ovms.yaml -f k8s/cam.yaml
python3 infer_load.py http://<node-ip>:8000 mobilenet,yolov5su --seconds 60 --threads 2
```

| Pod | Image content | Notes |
|---|---|---|
| `ovms` | OVMS 2026.5.1 + `ovms/start.ps1` | hostPort 8000 (REST) / 9000 (gRPC); models mobilenetv2 and yolov5su |
| `camsim` | Windows Python + `cam/sim/gvsim.py` | GigE Vision simulator, 1280×1024 Mono8, `SIM_FPS` |
| `camgrab` | Aravis 0.8.33 (MSYS2 build) + `cam/grab/arv_infer.py` | Finds the camera by GVCP discovery, posts every newest frame to OVMS (KServe v2 REST, binary tensors) |
| `edgeapp` | PowerShell HTTP listener | Used for the upgrade test (`v1` → `v2`) |
| `ovms-accel` | same as `ovms` | Requests `microsoft.com/directx` and `intel.com/npu`, falls back to CPU |
| `ovms-gpu` | same as `ovms` | Intel iGPU on a physical node, see below |

## What needs administrator rights

`install-edge.ps1` as a whole requires an elevated session (`#requires -RunAsAdministrator`), and
almost every step that changes the machine really needs it. The table follows what each step does in
the code; the steps were not run one by one as a standard user.

| Step in `install-edge.ps1` | What it does | Admin |
|---|---|---|
| 1. Read config | Reads `edge-config.json`: cloud server, node name, token, registry, versions, pod subnet | no |
| 2. Windows feature | Enables `Containers`; needs a reboot the first time (exit code 3010, run the script again) | **yes** |
| 3. Artifacts | Takes containerd, nerdctl, crictl, CNI and KubeEdge from `payloadDir`, or downloads them when `allowDownload` is true | no (the folder must be writable) |
| 4. containerd | Unpacks to `C:\Program Files\containerd`, writes the config (process isolation, registries, nat network), sets machine-wide environment variables, registers and starts the service | **yes** |
| 5. EdgeCore | `keadm join` with the token, writes `C:\etc\kubeedge`, registers the `edgecore` service, sets restart rules | **yes** |
| 6. Device plugin | Copies the binary and creates a scheduled task that runs as SYSTEM at startup | **yes** |
| 7. Summary | Prints service state and log locations | no |

**Without admin**

- Preparation: fill in the config file and download all artifacts into `payloadDir` beforehand
  (offline install; the elevated part then needs no internet access).
- Everything on the cloud side: get the join token, build and push images, `kubectl apply`, check that
  the node is `Ready`, read pod logs. After the installation all workloads are managed from there.

**Admin, outside `install-edge.ps1`**

- Windows Update to the required build before installing, and the reboot before images are pulled.
- Operations on the node itself: restarting the services, reading the EdgeCore and containerd logs,
  `crictl` / `nerdctl` / `ctr` (containerd listens on a named pipe that only administrators can open).
- `installer/device-runtime.ps1` (only for USB variant B: containerd runtime handler for several device
  classes; restarts containerd and EdgeCore) and `installer/winusb-bind.ps1` (driver package, certificates in the
  machine's Root and TrustedPublisher stores).
- TPM node identity: `devid.exe` (the TPM is only open to administrators), `installer/spire-agent.ps1`
  (service, task as SYSTEM, files in `C:\Program Files\spire`) and `installer/edgecore-spire.ps1`
  (EdgeCore configuration, restart, reload task). On the cloud side no root is needed: the SPIRE
  server is a container, but its operator reads the KubeEdge CA key.
- The node tuning under `naiwo/`: P-core pinning and monitoring (scheduled tasks as SYSTEM),
  power settings (`powercfg`).
- `uninstall-edge.ps1`.

In practice an administrator is needed once per node (installation) and for troubleshooting on the
node, but not for daily work: containers are started, upgraded and removed through Kubernetes.

## What you need to know (not in the manuals)

1. **The Windows host must be patched.** On the unpatched 26100.1742 every Server Core container died
   with *"The virtual machine or container exited unexpectedly"*. After the cumulative update both
   `servercore:10.0.26100.7462` and `ltsc2025` start. Server 2025 images moved to a different revision
   series (26100.32xxx+) than Windows 11 clients, so pick the base by revision, not "latest".
2. **Use single-manifest image copies.** containerd's platform matcher rejects index entries whose build
   differs from the host. The containerd registry host directory on Windows is `host_port_`
   (trailing underscore), e.g. `certs.d\192.168.4.51_5005_\hosts.toml`.
3. **Pod network outside 172.16.0.0/12, and no Hyper-V feature.** Hyper-V's "Default Switch" takes a random
   /20 from that range at every boot. When it landed inside the pod subnet (172.30.0.0/16), HNS could not
   create the `nat` network (`hcnCreateNetwork ... duplicate name exists`) and no pod started after a
   reboot. Process isolation only needs the *Containers* feature.
4. **`automountServiceAccountToken: false` for edge pods.** With the default API-token volume, EdgeCore
   could not mount it after an offline reboot (`failed to fetch token: serviceaccount length from meta db
   is 0`) and the pods stayed down until the cloud came back. Pods that do not call the Kubernetes API
   lose nothing by turning it off.
5. **Server Core has no Visual C++ runtime and no OpenCL.** `ovms.exe` exits silently without
   `vcruntime140.dll`/`msvcp140.dll`; and `AUTO:GPU,CPU` fails completely when the GPU plugin cannot load.
   The image ships the DLLs, and `ovms/start.ps1` removes devices the container cannot use.
6. **A pod memory limit on Windows is a commit limit for the whole container**, including its ~25 Windows
   system processes. numpy/OpenBLAS commits about 32 MB per CPU thread at import (241 MB on 8 vCPUs,
   16 MB with `OPENBLAS_NUM_THREADS=1`), which pushed a 60 MB program over a 512 Mi limit.
7. **Slow container start.** On the first day every start took exactly 141 s (*"The LSM service hung on
   starting"* inside the container); EdgeCore's default 2 min `runtimeRequestTimeout` then fails every
   start, hence `5m0s` in the config. After later reboots starts took under 30 s; the cause was not found.
8. **Pod-to-pod traffic works directly** on the HNS nat network, including GVCP broadcast discovery.
   A hostPort is reachable from other pods through the node IP, not through the gateway address.
9. **Name matching for NPUs must be whole-word**: "NPU" also matches "USB I**npu**t Device".

## Test results

Edge node: 8 vCPU / 16 GB, Windows 11 Enterprise LTSC 26100.9457, CPU inference only.

### Does a 2 GB base image need 2 GB of RAM per container? No.

The image is disk and its layers are shared. Working set as kubelet reports it:

| Container | RAM |
|---|---|
| OVMS with two models | ~250 MB |
| Small apps (HTTP app, camera simulator, Aravis grabber) | ~80–150 MB |
| Empty sandbox (pause) | ~23 MB private |

### Upgrade

`kubectl set image deploy/edgeapp ...:v2` with `maxSurge 1 / maxUnavailable 0`: the new pod was ready after
148 s (141 s of that was the start hang), the old pod answered until then.

### Without control-plane access

Cloud blocked in the node's firewall:

| Step | Result |
|---|---|
| Disconnect | Node `NotReady` in the cloud; all pods keep running, pipeline unaffected |
| Kill `ovms.exe` | EdgeCore restarts the container from the local image; 4 failed inferences per model meanwhile |
| Restart EdgeCore | Containers untouched |
| Reboot the node | After the fixes in items 3 and 4: **5 of 5** offline reboots bring all four containers back, 17–30 s after boot |
| Reconnect | Node `Ready` again within 90 s |

Before those two fixes, offline reboots failed twice (once per cause) and passed once by luck.

### Stability, 60 minutes at 15 fps

Camera simulator → Aravis → OVMS (mobilenet + yolov5su), plus one extra client from the Linux host.

| Metric | Result |
|---|---|
| Frames grabbed | 55 419 at 15.0 fps, 103 incomplete (0.19 %), 0 timeouts |
| Inferences through the camera chain | 11 511 per model, 0 errors (mobilenet p50 31 ms, yolov5su p50 188 ms) |
| Extra client | ~112 000 inferences in 50 min (~37/s), 0 errors, p50 17 ms |
| Restarts | 0 |

| Container | CPU avg / max (of 8 vCPU) | RAM min / avg / max | first → last 10 min |
|---|---|---|---|
| ovms | 40 % / 47 % | 240 / 252 / 264 MB | 253 → 252 MB |
| camgrab | 7 % / 12 % | 83 / 103 / 131 MB | 117 → 101 MB |
| camsim | 6 % / 12 % | 95 / 100 / 148 MB | 118 → 97 MB |
| edgeapp | 0 % | 88 / 90 / 97 MB | 92 → 89 MB |
| whole node | 75 % / 80 % | 3.1 / 3.2 / 3.3 GB | 3.25 → 3.18 GB |

The same chain then ran 8.6 hours unattended: 466 000 frames (184 incomplete), 128 565 inferences per
model, 0 errors.

### Footprint at 1 image per 20 seconds

16 minutes, 57 frames, 0 errors. CPU is a share of the whole node (8 vCPU = 100 %).

| Part | CPU avg | Private memory | Working set (kubelet) |
|---|---|---|---|
| EdgeCore | 0.1 % | 51 MB | – |
| containerd | 0.01 % | 37 MB | – |
| containerd shims (4) | 0 % | 69 MB | – |
| device plugin | 0 % | 20 MB | – |
| **KubeEdge side** | **0.11 %** | **177 MB** | – |
| ovms | 0.41 % | 365 MB | 256 MB |
| edgeapp | 0.17 % | 150 MB | 95 MB |
| camsim, camgrab | 0.16–0.24 % each | 124–146 MB each | 96 MB, 78 MB |
| pause sandboxes (4) | 0 % | 4 × 23 MB | – |
| **All containers** | **0.98 %** | **877 MB** | 525 MB |
| **KubeEdge + containers** | **1.09 %** | **1 054 MB** | – |
| Whole node incl. Windows | 3.7 % (peak 28.9 %) | 3.1 GB used | – |

Private memory per container includes the container's own Windows services.

## Intel iGPU inference in a process-isolated container (verified)

Verified on a physical node: Intel i7-13620H, Intel UHD Graphics (driver 32.0.101.7088) plus an NVIDIA
RTX 2050, Windows 11 Enterprise LTSC 2024 (26100.9457), same Server Core image as above.

`gpu-plugin/` is a Kubernetes device plugin for Windows. It advertises `microsoft.com/directx`
(and `intel.com/npu`); on allocation it returns the device class
`class://5B45201D-F2F2-4F3B-85BB-30FF1F953599`, which containerd/HCS assigns to the container, and
the host's GPU driver registry values in the environment variable `ACCEL_GPU_DRIVERS`.

```bash
kubectl apply -f k8s/ovms-gpu.yaml     # limits: microsoft.com/directx: 1, OVMS_TARGET_DEVICE=GPU
```

What the container gets from the device class, and what it does not:

| | In the container |
|---|---|
| Adapters (DXGI), Direct3D 11 and 12 devices on Intel and NVIDIA | work out of the box |
| Host driver files | mapped read-only to `C:\Windows\System32\HostDriverStore` |
| `OpenCL.dll` loader in System32 | present (copied in by the GPU drivers) |
| NVIDIA OpenCL driver | found automatically |
| Intel OpenCL driver (`igdrcl64.dll`) | **not found**, and when loaded by hand it reports no device (`clIcdGetPlatformIDsKHR` = -6) |

Two consequences that are easy to miss:

1. **On a node with an NVIDIA card, OpenVINO `GPU` silently ran on the NVIDIA GPU** through NVIDIA's OpenCL
   driver (OVMS logged "Available devices: CPU, GPU", 265 MB of GPU memory on the RTX 2050, yolov5su 600 ms).
   Nothing in the OVMS log shows which adapter it is; check `GPU Process Memory` per adapter LUID on the
   host (`naiwo/gpu-usage.ps1`).
2. **Intel's OpenCL runtime needs its display-class registry key**, which the container does not have:
   `HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\<same index as on the host>`
   with `OpenCLDriverName` and `DriverStorePathForComputeRuntime` pointing into `HostDriverStore`.
   A key at another index does not help. The driver is then registered for the loader under
   `HKLM\SOFTWARE\Khronos\OpenCL\Vendors`.

`ovms/start.ps1` does this at container start from `ACCEL_GPU_DRIVERS` (adapters matching `OVMS_GPU_VENDOR`,
default `Intel`). After that OVMS logs "Available devices: CPU, GPU.0, GPU.1", `GPU` is the Intel iGPU,
`igdrcl64.dll` is loaded in `ovms.exe`, and its GPU memory and engine load are on the Intel adapter only.
No junctions, no extra volumes, Server Core is enough (the full Windows base image is not needed).

| yolov5su 640x640 FP32, one client | p50 | p95 | rate |
|---|---|---|---|
| Intel UHD (iGPU), `GPU` | 147 ms | 158 ms | 6.7/s |
| CPU pod on the same node, limit 4 CPUs | 891 ms | 934 ms | 1.1/s |
| NVIDIA RTX 2050 through OpenCL (the accidental case) | 596 ms | 621 ms | 1.7/s |

| mobilenetv2 224x224, one client | p50 | rate |
|---|---|---|
| Intel UHD (iGPU) | 29 ms | 28.3/s |
| CPU pod | 39 ms | 24.4/s |

During the yolov5su load `ovms.exe` used about 0.7 CPU cores and 19 % of the Intel adapter's 3D engine;
working set 556 MB, 114 MB shared GPU memory. The first inference after start is slow (kernels are
compiled; a mixed load right after start got 1 answer in 50 s), so warm up before measuring.

Other things learned on the physical node:

- **Windows 11 Home has no Containers feature** (no HCS/HNS at all). Pro, Enterprise or IoT Enterprise is needed.
  `naiwo/` installs the Enterprise LTSC evaluation next to an existing Windows without a USB stick:
  shrink C:, `dism /Apply-Image` to a new partition, inject the running system's drivers, answer file,
  `bcdboot`. Make the new entry the default before the first boot (setup reboots once).
- **Pull images only after the cumulative update is installed and the node rebooted.** Layers unpacked on
  26100.1742 failed on 26100.9457 with *"The container image contains a layer with an unrecognized
  format"*; `crictl rmi` timed out, the snapshots had to be removed with `ctr snapshots rm`.
- The device class assigns **all** DirectX adapters of the node to the container, not one of them.

**Not verified:** NPU (`intel.com/npu`; no node with an NPU, the device class GUID is an assumption),
and several pods sharing the iGPU at the same time.

### Camera chain on the iGPU, 60 minutes

`k8s/cam-naiwo.yaml`: camsim (15 fps requested) → camgrab → `ovms-gpu` on the Intel UHD, plus a
two-thread mobilenet client from the Linux host for 50 minutes.

| Metric | Result |
|---|---|
| Frames grabbed | 41 211 in 61 min (11.2 fps on average, see below), 21 incomplete (0.05 %), 0 timeouts, 0 reconnects |
| Inferences through the camera chain | 15 009 per model, 0 errors (mobilenet p50 47 ms / p99 94 ms, yolov5su p50 94 ms / p99 187 ms) |
| Extra client | 293 697 inferences in 50 min (97.9/s), 0 errors, p50 18 ms, p99 52 ms |
| Restarts, OVMS error lines | 0, 0 |

| Part | CPU avg / max (of 16 logical CPUs) | RAM min / avg / max | first → last 10 min |
|---|---|---|---|
| ovms-gpu | 6.1 % / 8.6 % | 529 / 535 / 557 MB | 534 → 536 MB |
| camgrab | 5.6 % / 7.0 % | 96 / 113 / 143 MB | 123 → 111 MB |
| camsim | 4.8 % / 6.6 % | 119 / 125 / 154 MB | 136 → 122 MB |
| Defender (MsMpEng) | 5.5 % / 7.1 % | 336 MB avg | – |
| whole node | 33 % / 37 % | 5.0 / 5.2 / 5.3 GB | 5.09 → 5.23 GB |
| Intel UHD, 3D engine | 45 % / 62 % | OVMS GPU memory 114–120 MB | 115 → 115 MB |
| NVIDIA RTX 2050 | 0 % | 0 MB | – |

The camera only reached 11–14 fps instead of 15: on this hybrid CPU (6 P-cores + 4 E-cores, Balanced
power plan) Windows ran the container processes on the four E-cores at about 60 % of nominal frequency
while the P-cores stayed mostly idle, and camsim hit its 1-CPU limit. Setting the heterogeneous
scheduling policy (`SCHEDPOLICY`) to "prefer performant" or "performant only" did not move the load.

### Pinning containers to the P-cores

`naiwo/pin-pcores.ps1` finds the cores with the highest efficiency class and sets that affinity mask on
every process in a container session; children inherit it. `naiwo/pin-task.ps1` runs it every 5 s as the
scheduled task `lab-pin-pcores`, so restarted and new containers are picked up (verified by deleting
pods). It is a host-side workaround: containerd 1.7 has no CPU affinity setting for Windows containers.

| One client, same node | E-cores (default) | Pinned to P-cores |
|---|---|---|
| CPU-only OVMS (limit 4 CPU), yolov5su p50 | 1 101 ms | 685 ms |
| CPU-only OVMS, mobilenet p50 | 36 ms (24/s) | 21 ms (46/s) |
| Camera chain on the iGPU: frame rate | 14.0 fps | 14.9 fps |
| Camera chain on the iGPU: mobilenet / yolov5su p50 | 47 / 94 ms | 31 / 78 ms |
| camsim / camgrab CPU | 0.92 / 0.91 cores | 0.63 / 0.70 cores |

CPU-only yolov5su is still slower than in the VM (188–296 ms); the reason is not known.

## USB3 Vision cameras (Aravis / libusb) in a process-isolated container

Status: **verified with a Basler acA2500-14uc** (USB 3.0, 2592×1944, BayerGB8) on `naiwo-edge`, in two
variants. Recommended: variant A, which needs nothing on the node beyond the device plugin.

### The problem, measured

Aravis talks to USB3 Vision cameras through libusb. libusb finds a device by walking hub → device and
reads every descriptor *through the hub*. `naiwo/usb-ctest.ps1` runs `cam/usb/usb_probe.py` (libusb)
and `cam/usb/winusb_open.py` (plain WinUSB, no libusb) in throw-away containers
(`ctr run --device class://…`), camera bound to WinUSB on the host:

| Device classes given to the container | Stock libusb 1.0.30 | Plain WinUSB open of the camera | libusb with our change |
|---|---|---|---|
| none | sees 0 devices | fails | camera not found |
| WinUSB interface GUID of `winusb-bind.ps1` only | 0 | **works** | camera not found |
| USB device (`A5DCBF10-…`) only | 0 | **works** | **camera found and opened** |
| USB hub (`F18A0E88-…`) only | 10, camera cannot be opened | fails | same as stock |
| USB device + hub | 10, **camera opened** | works | same as stock |
| + host controller, + WinUSB GUID | no difference | | |

So stock libusb needs exactly two classes (device + hub; the host controller class is not needed), but
the camera itself is reachable with one. The hub is only needed because of how libusb enumerates.

**Kubernetes delivers only one class:** the kubelet merges the device specs of a container by
`ContainerPath`, and containerd's Windows CRI rejects a non-empty one (`unexpected ContainerPath …,
must be empty`). Whatever a device plugin returns, exactly one class reaches the container. Ways around
it that do **not** work here:

- a unique `ContainerPath` per device spec: rejected by containerd (above);
- `runtimeClassName`: EdgeCore does not sync RuntimeClass objects (`runtimeclass … not found`);
- containerd `base_runtime_spec` with the classes: containerd 1.7 adds `linux.cgroupsPath` to a base
  spec and hcsshim then fails with `MountLCOWLayers cannot be called for process-isolated containers`.

### Common to both variants

1. **WinUSB driver on the host** (`installer/winusb-bind.ps1`): libusb can only open WinUSB devices.
   The script generates an INF for the camera's VID:PID that includes the inbox `winusb.inf`, signs a
   catalog with a throw-away self-signed certificate and installs it with `pnputil`; `-Remove` undoes
   it. While bound, the vendor SDK (pylon) cannot use the camera. The Basler shows up as a composite
   device whose USB3 Vision function has no driver; the script binds the whole device.
2. **Device plugin** (`gpu-plugin/`, resource `usb3vision.org/camera`, 1 slot per camera): finds cameras
   (USB3 Vision interface, or bound by `winusb-bind.ps1`, or a known vendor id), schedules the pod and
   gives the container the USB device class. It also puts the full class list in the environment
   (`ACCEL_USB_DEVICE_CLASSES`), which only variant B uses.
3. **Grabber** (`cam/grab/arv_infer.py`): `CAM_PROTOCOL=usb3`, GigE-only settings skipped for other
   cameras, trigger off / continuous acquisition, Mono/Bayer 8–16 bit, RGB8, BGR8, `CAM_PIXEL_FORMAT`,
   `CAM_SERIAL`, `CAM_USB_MODE`. When no USB camera is found it prints what libusb sees.

### Variant A (recommended): one class, libusb reads the descriptors from the camera

`libusb-container/apply.py` changes one file of libusb 1.0.30 (`os/windows_winusb.c`, 139 lines added,
5 changed): when the parent hub cannot be opened, the device and configuration descriptors
are read from the device itself through WinUSB, and hubs that cannot be opened get placeholder
descriptors. When the hub can be opened the code path is the original one. `libusb-container/build.sh`
cross-compiles the DLL (mingw-w64 in a Debian container); `cam/build.sh` puts it into the image in
place of the MSYS2 one (`camgrab:v4`; `STOCK_LIBUSB=1` keeps the MSYS2 DLL, `camgrab:v4-stocklibusb`).
Aravis is unchanged.

Node: device plugin only. Pod: `k8s/cam-usb.yaml`, an ordinary pod with
`limits: usb3vision.org/camera: 1`: default runtime handler, no annotation, one device in the spec.

Limits of the change: bus address and negotiated speed are not available without the hub (address =
port number, speed derived from the USB version in the descriptor); a WinUSB device that is already
open in another process is not listed (WinUSB allows one open handle); devices without the WinUSB driver
are not listed. libusb is LGPL-2.1: the change is published here as source.

### Variant B: two classes through a shim wrapper, unmodified libusb

`device-shim/` (`containerd-shim-devices.exe`) is configured as the `runtime_path` of a runtime handler.
On `start` it adds the classes from `ACCEL_*_DEVICE_CLASSES` to `windows.devices` in the bundle's
`config.json`, then runs the real `containerd-shim-runhcs-v1.exe` (same idea as
nvidia-container-runtime on Linux). `installer/device-runtime.ps1` installs it. The handler is selected
with the pod annotation `io.kubernetes.cri.untrusted-workload: "true"` (`k8s/cam-usb-shim.yaml`); on
plain Kubernetes a RuntimeClass with handler `runhcs-wcow-process-devices` does the same. containerd
warns that the `untrusted_workload_runtime` setting goes away in 2.0, where a runtime named `untrusted`
replaces it (not tested).

### Results with the Basler acA2500-14uc

Camera → Aravis → resize → OVMS on the iGPU (mobilenet + yolov5su), full resolution, asynchronous
transfers, pod limit 2 CPUs. Each run 30 minutes.

| | Variant A (one class, changed libusb) | Variant B (shim, stock libusb) |
|---|---|---|
| Frames received | 18 851 | 18 842 |
| Frame rate | 10.4–10.5 fps | 10.4–10.5 fps |
| Incomplete frames / timeouts / reconnects | 0 / 0 / 0 | 0 / 0 / 0 |
| Inferences per model, errors | 2 215, 0 errors | 2 210, 0 errors |
| Classes in the container spec | 1 | 2 (1 from Kubernetes + 1 from the shim) |
| Changes on the node besides plugin and driver | none | shim binary, containerd config, containerd restart |
| Changes in the image | libusb DLL replaced | none |
| Pod spec | ordinary | annotation (or RuntimeClass) |
| USB devices visible to the container | the device class: raw device handles, no hubs | all devices and hubs |

Variant A also: grabber process about 1.0 core and 126 MB RSS, flat over the run; pod deleted three times, camera
found again 6–9 s after each delete; synchronous transfers (`CAM_USB_MODE=sync`) work as well (10.2 fps over
1 minute). The camera's nominal rate is 14 fps; why it delivers 10.5 fps here was not investigated (same
in both variants).

Long run of variant A (same pod, started 2026-12-15 21:27, read 2026-12-18 14:55): 65 hours,
2 452 136 frames, 0 incomplete, 0 timeouts, 0 reconnects, 285 647 inferences per model with 0 errors,
0 container restarts; container memory 163–187 MB without a trend, process handles 292 as after 30
minutes; no USB or power events in the System log. The libusb change only runs during enumeration:
`naiwo/usb-stress.ps1` (20 000 enumerations in one context plus 2 000 init/exit cycles, in a container
with one device class, camera in use by the pod) kept the handle count constant and grew private
memory by 0.9 MB. Not covered: the same stress with the camera free (the path that opens it).

**Physical unplug and replug (variant A, 2026-12-18, after 66 hours of streaming): recovers in the same
container.** Cable out about 15:39:13, `no frames for 30 s` at 15:39:43, ten reconnect attempts, cable
back in, `camera: Basler acA2500-14uc …` at 15:40:24 and 10.4 fps in the next report. About 70 s
without frames, 1 incomplete frame, 0 container restarts, same process. Tested once.

**A camera that was not there when the container started could not be opened from inside it**, in
either variant. Tested by disabling the device in PnP, starting the pod, and enabling the device again
(different from the replug above, where the container had the camera at start): variant B lists the camera but `libusb_open` fails, variant A
does not list it, and a plain WinUSB `CreateFile` on the device path returns error 2. A new container
sees it. The grabber therefore exits after `CAM_EXIT_AFTER` seconds without a camera (60 in the
manifests) and the kubelet restarts the container: measured, camera found 5 s after the exit. After
repeated failures the kubelet's restart back-off applies (up to 5 minutes).

One exception was seen: when the WinUSB driver was bound while a variant B pod was already running
(same device node, new driver), that pod could open the camera about 20 s later.

### Which one

Variant A is the smaller and more robust change for a cluster: nothing in containerd is touched, it
does not depend on an annotation that containerd is phasing out, pods need no special handler, and it
works wherever a device plugin works. Its cost is one changed source file to carry along when libusb
is updated. Variant B keeps every binary stock, but adds a component to the container start path of
the node; choose it when changing the image is not possible (third-party image) or when a workload
needs several classes for another reason (the NPU resource has two, still untested).

A further step, not built: let libusb find the camera through the WinUSB interface GUID alone. Then
the container could get only that class and would see only bound cameras (the plain WinUSB test above
shows the open works), at the price of a larger change in libusb's enumeration.

### Connecting a camera

```powershell
.\winusb-bind.ps1 -List                              # find VID:PID, "<-- USB3 Vision" marks candidates
.\winusb-bind.ps1 -VendorId 2676 -ProductId BA02     # Basler acA2500-14uc
```

Within a minute the node advertises `usb3vision.org/camera: 1` and the pending `camgrab-usb` pod
starts. Its log shows `camera: Basler acA2500-14uc at … (USB3 Vision, BayerGB8)` and frame counts, or
the libusb view when no camera is found. `naiwo/usbstate.ps1` shows what the running container really
got (handler, devices in the spec, last shim and plugin activity).

## TPM node identity with SPIRE (verified on the physical node)

**The problem.** A KubeEdge node proves who it is with a certificate and a key in two files. It gets
them by showing a join token that every node shares, the certificate is valid for a year, and `keadm`
leaves the key readable by every local user (`BUILTIN\Users`). Whoever copies `C:\etc\kubeedge` is that
node for a year, and KubeEdge has no revocation. EdgeCore v1.23.1 has no TPM or PKCS#11 support: it
loads the key with `tls.LoadX509KeyPair` in three places.

**The solution, without patching KubeEdge.** [SPIRE](https://spiffe.io) issues the node certificate,
and only to a machine that proves, with its TPM 2.0, that it is the machine it claims to be. EdgeCore
keeps reading two files; they now hold a certificate that lives for 24 hours and can only be renewed
through the TPM.

```
 Linux host                                        Windows edge node
 ┌─────────────────────────────────────┐          ┌──────────────────────────────────────────────┐
 │ KubeEdge CA (secret casecret)       │          │ TPM 2.0: EK (maker's certificate),           │
 │   └─signs─► SPIRE server CA (30 d)  │          │          DevID key (cannot leave the TPM)    │
 │ SPIRE server :18081                 │ ◄──────► │ spire-agent (service)  node attestation      │
 │   tpm_devid: DevID CA + maker's CAs │ tpm_devid│   └─► spiffe-helper (task, SYSTEM)           │
 │   kubeedge-subject plugin (CN)      │          │         writes C:\etc\kubeedge\spire\        │
 │ CloudHub :10000/:10004  ◄───────────┼──────────┤ EdgeCore   server.crt + server.key (24 h)    │
 │   trusts the KubeEdge CA, unchanged │   mTLS   │ edgecore-cert-reload (task, every 5 min)     │
 └─────────────────────────────────────┘          └──────────────────────────────────────────────┘
```

SPIRE was chosen over Keylime: Keylime's agent is Linux-only (IMA, Linux tools) and it monitors boot
and runtime integrity; it does not hand out the certificate EdgeCore needs.

### What had to be solved

| Finding | Consequence |
|---|---|
| CloudHub accepts any client certificate that chains to the KubeEdge CA, and that CA has no path-length limit | The SPIRE server's CA is signed by the KubeEdge CA (`UpstreamAuthority "disk"`). CloudCore is not touched. EdgeCore sends the chain (leaf + SPIRE CA) from `server.crt`. |
| EdgeCore refuses a certificate whose CN is not `system:node:<node name>`; then it falls back to the token and panics when there is none | SPIRE's default subject is `O=SPIRE`. A small CredentialComposer plugin (`spire/kubeedge-subject`) sets `O=system:nodes, CN=system:node:<name>` for SPIFFE IDs `/kubeedge/node/<name>`. |
| EdgeCore would rotate the certificate itself (`rotateCertificates: true`) | Switched off; the token is removed from `edgecore.yaml`. |
| EdgeCore's main channel reads the files at every reconnect, but the stream tunnel (`kubectl logs`/`exec`) loads the certificate once at start. Measured: after the start-up certificate expired and the tunnel connection dropped, it kept failing with `tls: expired certificate`, while the main channel reconnected by itself | A task restarts the `edgecore` service when the certificate file is newer than the process (containers keep running). The lifetime must be well above 10 minutes, twice the 5-minute check. |
| `Restart-Service edgecore` starts the new process before the old one has let go: that start dies, and Windows restarts the service 10–60 s later | The scripts stop, wait for the process to exit, then start: one clean start. |
| SPIRE has no DevID provisioning tool, and the existing one (HPE) is for Linux | `spire/devid`: one Go program for both sides, through Windows TBS on the node. |
| The EK certificate of Intel PTT has no download link for its issuer | The issuer chain is in the registry (`naiwo/ek-chain.ps1`); the upper CAs and the root come from Intel (`tsci.intel.com`). `spire-server.sh` only trusts certificates that verify up to the Intel OnDie root. |
| spiffe-helper is published for Linux only | Cross-compiled (`spire/helper/build.sh`); daemon mode works on Windows, its reload signal does not (hence the task above). |

### Setup

Cloud side, once (`nuc2/`, `spire/`):

```bash
bash spire/devid/build.sh              # devid (Linux) + devid.exe, in a Go container
bash spire/kubeedge-subject/build.sh   # the subject plugin
bash spire/helper/build.sh             # spiffe-helper.exe
# first: naiwo/ek-chain.ps1 on the node, its endorsement-ca.pem (issuer chain of the EK) into spire/work/
bash spire-server.sh                   # DevID CA, endorsement CAs, SPIRE server container on :18081
```

Per machine, once, as administrator on the node and as the CA operator on the Linux host. The
inventory line binds the TPM (hash of its EK public key, printed by `devid.exe probe`) to a node name:

```
node>  devid.exe probe                                   # TPM usable? prints the EK hash
ca>    echo "<EK hash> naiwo-edge" >> inventory.txt
node>  devid.exe request  -dir C:\ke\spire\devid         # DevID key + attestation key in the TPM -> request.json
ca>    devid challenge -dir enroll/naiwo-edge -inventory inventory.txt -endorsement-ca run/conf/endorsement-ca.pem
node>  devid.exe activate -dir C:\ke\spire\devid         # only this TPM can solve challenge.json -> response.json
ca>    devid issue    -dir enroll/naiwo-edge -ca ca      # devid.crt.pem, CN = node name, 2 years
ca>    bash spire-node.sh naiwo-edge                     # who may get CN=system:node:naiwo-edge
```

`challenge` checks that the EK certificate chains to the manufacturer, that the EK is in the
inventory, and that the DevID key was created in a TPM, cannot be exported and was certified by the
attestation key; `issue` checks that the secret was decrypted, which only the TPM holding that EK can do.

On the node (the join with the token happens first, as before; `edge-config.json` → `spire.enabled`
does the next two steps from `install-edge.ps1`):

```powershell
.\spire-agent.ps1 -ServerAddress 192.168.4.51 -Helper    # agent service + helper task, files for SYSTEM/Administrators only
.\edgecore-spire.ps1 -Enable                             # EdgeCore uses C:\etc\kubeedge\spire, no token, reload task
.\edgecore-spire.ps1 -Disable                            # back to the saved configuration
```

The registration entry lets one process fetch the node certificate: the one running as
`NT AUTHORITY\SYSTEM` from `C:\Program Files\spire\bin\spiffe-helper.exe`, on the machine whose DevID
certificate carries that node name.

### Results on naiwo-edge (Intel PTT firmware TPM 2.0, Windows 11 LTSC), 2026-12-22

| Check | Result |
|---|---|
| TPM through Windows TBS (`devid.exe probe`) | Storage root key, EK from the standard RSA template, EK certificate in NV, endorsement policy session: all ok, with empty hierarchy passwords |
| EK certificate chain | `CSME ADL PTT 01SVN` ← Kernel CA ← ROM CA ← ODCA issuing CA ← ODCA intermediate ← Intel OnDie root: `openssl verify` ok |
| DevID provisioning | Certificate issued. The CA refused each of: EK not in the inventory, EK chain without the Intel CAs, another key in place of the DevID key, a wrong challenge response |
| Node attestation | Agent `spiffe://kubeedge.lab/spire/agent/tpm_devid/4e4e13eb…`, about 6 s |
| The same DevID files on another machine's TPM | Refused: `tpm2.Load failed … integrity check failed`; no agent created |
| Node certificate | `O=system:nodes, CN=system:node:naiwo-edge`, SAN `spiffe://kubeedge.lab/kubeedge/node/naiwo-edge`, issued by `SPIRE kubeedge.lab` ← `KubeEdge` |
| CloudHub ports 10000 and 10004 (`spire/tlscheck`) | SPIRE certificate accepted; self-signed certificate with the same name refused |
| EdgeCore on the SPIRE certificate | Node `Ready`; no token in `edgecore.yaml`; key files readable by SYSTEM and Administrators only |
| Certificate and key copied to another machine | Accepted by CloudHub while valid; refused 15 s after expiry (`tls: expired certificate`) |
| Renewal, 15-minute lifetime, 36 minutes, sampled once a minute | `Ready` 40 of 40; `kubectl logs` 39 of 40 (the miss fell inside a restart); 5 renewals, each followed by one clean EdgeCore restart; the other containers: 0 restarts |
| The same without the reload task (5-minute lifetime) | Main channel: reconnected by itself with the renewed file. Stream tunnel: failed with `tls: expired certificate` until EdgeCore was restarted |
| Cut off from the cloud host for 21 minutes; node certificate (15 min) and agent identity (10 min) both expired | After the reconnect: agent attested again through the TPM after 34 s, new node certificate after 77 s, node `Ready` after 2 min 12 s, `kubectl logs` after 5 min. Nothing was done by hand after the reconnect |
| Reboot of the node | Agent attested 7 s after EdgeCore started, node `Ready`, pods back; one EdgeCore restart by the reload task 4.5 min later (the certificate written at boot is newer than the process) |

The 21-minute test first showed a fault, now fixed in `spire-agent.ps1`: the agent ends itself when its
identity has expired and the server cannot be reached, and Windows leaves a service that stops with
an error stopped unless the failure flag is set. The flag was set during that outage and the agent
started once by hand while still cut off; Windows then restarted it four times until the server
answered. A complete run with the flag set from the start was not repeated.

Not tested: a renewal at the real 24-hour lifetime (only 5 and 15 minutes were run), the rotation of
the SPIRE server's own CA (30 days), a SPIRE server outage, a second node, a TPM reset or firmware
update, `install-edge.ps1` with `spire.enabled` on a fresh machine and the SPIRE part of
`uninstall-edge.ps1` (both only syntax-checked; the two scripts they call were run several times).

### Limits

- **The TLS key is still a file.** It is readable by SYSTEM and Administrators only and is worthless
  after 24 hours, but an administrator on the node can use it during that time. Keeping it in the TPM
  needs a change in EdgeCore (a `crypto.Signer` in three places).
- **The first join still uses the token.** `keadm join` needs it to write the configuration and start
  EdgeCore; the switch to SPIRE comes after. A first start without any token was not built.
- **The old certificate stays valid** at CloudHub until it expires (here 2027-12-13); KubeEdge cannot
  revoke it. `edgecore-spire.ps1 -Enable` keeps it for `-Disable`. Delete
  `C:\etc\kubeedge\certs\server.key` when the node runs well on SPIRE; after that, going back needs a
  new join token.
- **The KubeEdge CA key is read by the SPIRE server** (`spire/run/conf/secret`, mode 600). Anyone with
  that key can make node certificates, with or without SPIRE; that was already true of the secret.
- **One EdgeCore restart per renewal** (twice a day at 24 h). Containers keep running; the node
  stays `Ready` in the measurements above. A longer lifetime means fewer restarts and a longer life for a stolen key.
- **Identity, not integrity.** Secure Boot is off on this node and nothing is measured: the TPM proves
  which machine it is, not what it runs. The node attestor has no PCR check.
- **Firmware TPM.** A firmware update or a reset of the TPM in the BIOS can change the storage root:
  then the DevID key no longer loads and the machine has to be provisioned again. Not tested.
- SPIRE's `tpm_devid` supports RSA keys only, the owner and endorsement hierarchies here have no
  password, and the DevID key has no password either: a local administrator can use it through the
  TPM (but not copy it).
- SPIRE server: one container with SQLite and its keys on disk, no backup, no high availability. If
  it is down longer than a certificate lifetime, nodes stay in the state described above until it returns.

## Monitoring and test scripts

| Script | Purpose |
|---|---|
| `vm/ps/mon-task.ps1` + `mon-worker.ps1` | SYSTEM task logging host, EdgeCore/containerd and per-container CPU/RAM to `C:\ke\mon.csv` every 30 s |
| `vm/ps/stab-report.ps1`, `total-report.ps1` | Summaries of that log |
| `nuc2/09-offline-test.sh`, `11-offline-reboots.sh` | Offline tests (firewall block, kill, EdgeCore restart, reboots) |
| `nuc2/infer_load.py` | Stdlib load generator for OVMS |
| `cam/memprobe.py` | Shows what the simulator commits at each step |
| `naiwo/gpu-usage.ps1` | On the host: which adapter `ovms.exe` uses (GPU memory and engine load per LUID), loaded OpenCL drivers |
| `naiwo/cexec.ps1` + `incont-example.ps1` | Run a PowerShell script inside a running container (`crictl exec -EncodedCommand`) |
| `nuc2/spire-server.sh`, `spire-node.sh` | SPIRE server container (also `cli …`), node registration, certificate lifetime, removal |
| `nuc2/spire-check.sh`, `spire-soak.sh`, `spire-watch.sh` | Node `Ready` and stream tunnel as the cloud sees them: once, every minute, or until a given time |
| `nuc2/spire-neg-othertpm.sh` | Negative test: attestation with copied DevID files on the Linux host's own TPM |
| `naiwo/svid-state.ps1`, `agent-tail.ps1`, `ec-events.ps1` | Node certificate and renewals; SPIRE agent state and recovery settings; EdgeCore starts and service events |
| `naiwo/fw-block.ps1` | Cuts the node off from chosen ports of the cloud host for a while |
| `naiwo/ekcert.ps1`, `ek-chain.ps1`, `acl-check.ps1` | EK certificate and its issuer chain from the TPM; who may read the key files |

## Layout

```
installer/   install-edge.ps1, uninstall-edge.ps1, edge-config.json, device-runtime.ps1, winusb-bind.ps1,
             spire-agent.ps1, edgecore-spire.ps1
k8s/         edgeapp, ovms, ovms-accel, ovms-gpu, cam (camsim + camgrab), cam-naiwo, cam-usb, cam-usb-shim
ovms/        start.ps1 (device selection, GPU/NPU fallback)
cam/         sim/ (GigE Vision simulator), grab/ (Aravis → OVMS), usb/ (libusb and WinUSB probes), build and fetch scripts
libusb-container/  libusb change for a container with one device class (apply.py, build.sh, patch)
spire/       TPM node identity: devid/ (DevID provisioning, Go), kubeedge-subject/ (SPIRE server plugin, Go),
             server/ (server.conf), helper/ (spiffe-helper build), tlscheck/ (client-certificate probe, Go)
gpu-plugin/  device plugin (Go): GPU, NPU, USB3 Vision cameras
device-shim/ shim wrapper that gives a container several device classes (Go); USB variant B
app/         edgeapp
nuc2/        Linux-host scripts: cloud, images, tests
vm/          unattended Windows 11 VM, vmrun.sh, ps/ (scripts run inside the node)
naiwo/       physical node: dual-boot LTSC install, GPU usage check, container debugging helpers
```

## License

MIT, see [LICENSE](LICENSE). It covers the scripts, manifests and code in this repository, not the
third-party software they download or build on (Windows, containerd, KubeEdge, OpenVINO Model Server, Aravis, libusb,
SPIRE, spiffe-helper).
Exception: `libusb-container/apply.py` and `container-single-class.patch` modify libusb and are under
libusb's licence, LGPL-2.1-or-later.
