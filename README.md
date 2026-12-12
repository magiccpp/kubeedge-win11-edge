# KubeEdge 1.23 edge node on Windows 11 — process-isolated containers, OVMS, GigE camera pipeline

A working lab that runs a **Windows 11 KubeEdge edge node** managed from a Linux control plane, with
everything on the edge running as **process-isolated Windows containers** (Server Core base):

- **Cloud:** minikube (Kubernetes 1.32) + KubeEdge CloudCore v1.23.1 on a Linux host
- **Edge:** Windows 11 (build 26100) with containerd 1.7.36, nerdctl, crictl and EdgeCore v1.23.1
- **Workloads:** OpenVINO Model Server (native Windows build), a GigE Vision camera simulator,
  an Aravis grabber that sends frames to OVMS, and a small HTTP test app
- **Extras:** a device plugin that advertises GPU/NPU device classes to Kubernetes (code level, see limits)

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
| `ovms-accel` | same as `ovms` | Requests `microsoft.com/directx` and `intel.com/npu` |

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

## GPU / NPU: verified at code level only

`gpu-plugin/` is a Kubernetes device plugin for Windows. It advertises `microsoft.com/directx` and
`intel.com/npu`; on allocation it returns the device class (`class://5B45201D-F2F2-4F3B-85BB-30FF1F953599`
for DirectX GPUs) that containerd/HCS assigns to the container. Verified: registration with EdgeCore,
allocation, the class appearing in the container's runtime spec, and OVMS falling back to CPU.
**Not verified:** inference on a real GPU or NPU (the lab node had neither), the OpenCL loader lookup in
the host driver store, and the NPU device class GUID, which is an assumption.

## Monitoring and test scripts

| Script | Purpose |
|---|---|
| `vm/ps/mon-task.ps1` + `mon-worker.ps1` | SYSTEM task logging host, EdgeCore/containerd and per-container CPU/RAM to `C:\ke\mon.csv` every 30 s |
| `vm/ps/stab-report.ps1`, `total-report.ps1` | Summaries of that log |
| `nuc2/09-offline-test.sh`, `11-offline-reboots.sh` | Offline tests (firewall block, kill, EdgeCore restart, reboots) |
| `nuc2/infer_load.py` | Stdlib load generator for OVMS |
| `cam/memprobe.py` | Shows what the simulator commits at each step |

## Layout

```
installer/   install-edge.ps1, uninstall-edge.ps1, edge-config.json
k8s/         edgeapp, ovms, ovms-accel, cam (camsim + camgrab)
ovms/        start.ps1 (device selection, GPU/NPU fallback)
cam/         sim/ (GigE Vision simulator), grab/ (Aravis → OVMS), build and fetch scripts
gpu-plugin/  device plugin (Go)
app/         edgeapp
nuc2/        Linux-host scripts: cloud, images, tests
vm/          unattended Windows 11 VM, vmrun.sh, ps/ (scripts run inside the node)
```
