# Entrypoint for the OVMS Windows container (process isolation).
#
# Device selection, all optional environment variables:
#   OVMS_TARGET_DEVICE   default device for every model. Default "AUTO:GPU,CPU":
#                        the iGPU when the container was given one, otherwise CPU.
#                        Other values: CPU, GPU, NPU, AUTO:NPU,GPU,CPU, HETERO:...
#   OVMS_NPU_MODELS      comma list of model names to run on the NPU *if one is visible*
#                        (they stay on the default device when it is not).
#   OVMS_NPU_REQUIRED    "1" = fail instead of falling back when the NPU is missing.
#   OVMS_SHAPE_<MODEL>   fixed input shape, e.g. "(1,3,224,224)". The NPU compiles
#                        static shapes only, so set it for models with dynamic inputs.
#   OVMS_NIREQ_<MODEL>   number of parallel infer requests for the model.
# A GPU/NPU is visible only when the pod requests microsoft.com/directx or
# intel.com/npu from the device plugin (which assigns the device class to the container).
$ErrorActionPreference = 'Stop'
$default = if ($env:OVMS_TARGET_DEVICE) { $env:OVMS_TARGET_DEVICE } else { 'AUTO:GPU,CPU' }
$env:PYTHONHOME = 'C:\ovms\python'
$env:PATH = "C:\ovms;C:\ovms\python;C:\ovms\python\Scripts;$env:PATH"

# What does this container see?
$gpus = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
$npus = @(Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
    Where-Object { $_.PNPClass -eq 'ComputeAccelerator' -or $_.Name -match 'AI Boost|\bNPU\b|Neural' } | ForEach-Object { $_.Name })
$npuModels = @(); if ($env:OVMS_NPU_MODELS) { $npuModels = $env:OVMS_NPU_MODELS.Split(',') | ForEach-Object { $_.Trim() } }
Write-Host "ovms-start: default_device=$default gpu_allocated=$($env:ACCEL_GPU_ALLOCATED) npu_allocated=$($env:ACCEL_NPU_ALLOCATED)"
Write-Host "ovms-start: video_controllers=[$($gpus -join '; ')] npus=[$($npus -join '; ')]"

# The GPU plugin needs a real adapter (not the Basic Display fallback) and an OpenCL loader.
# Server Core has no OpenCL.dll: when a GPU class was assigned, the host's driver store is
# mapped to System32\HostDriverStore, so take the loader from the Intel driver package there.
# (Driver-store part is code-level only: not testable without a GPU in the node.)
$realGpus = @($gpus | Where-Object { $_ -and $_ -notmatch 'Basic (Display|Render)' })
$opencl = Test-Path C:\Windows\System32\OpenCL.dll
if (-not $opencl -and $realGpus.Count -gt 0) {
    $dll = Get-ChildItem C:\Windows\System32\HostDriverStore\FileRepository -Recurse -Filter OpenCL.dll -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($dll) { Copy-Item $dll.FullName C:\ovms\OpenCL.dll -Force; $env:PATH = "$($dll.DirectoryName);$env:PATH"; $opencl = $true }
}
$gpuOk = ($realGpus.Count -gt 0) -and $opencl
$npuOk = $npus.Count -gt 0
Write-Host "ovms-start: gpu_usable=$gpuOk (real_adapters=$($realGpus.Count) opencl=$opencl) npu_usable=$npuOk"

# Drop devices this container cannot use, so "AUTO:GPU,CPU" becomes "CPU" instead of failing
# to load the GPU plugin. An explicit single device (GPU / NPU) is never rewritten.
function Resolve-Device([string]$dev) {
    if ($dev -notmatch '^(AUTO|MULTI|HETERO):(.+)$') { return $dev }
    $kind = $Matches[1]
    $list = @($Matches[2].Split(',') | ForEach-Object { $_.Trim() } | Where-Object {
        -not (($_ -match '^GPU' -and -not $gpuOk) -or ($_ -match '^NPU' -and -not $npuOk)) })
    if ($list.Count -eq 0) { return 'CPU' }
    if ($list.Count -eq 1) { return $list[0] }
    return "${kind}:$($list -join ',')"
}
$requested = $default
$default = Resolve-Device $default
if ($default -ne $requested) { Write-Host "ovms-start: $requested -> $default (unusable devices removed)" }

if ($npuModels.Count -gt 0 -and $npus.Count -eq 0) {
    if ($env:OVMS_NPU_REQUIRED -eq '1') { Write-Host 'ovms-start: NPU required but not visible in this container'; exit 3 }
    Write-Host "ovms-start: no NPU visible, [$($npuModels -join ',')] fall back to $default"
}

$models = Get-ChildItem C:\models -Directory | ForEach-Object {
    $name = $_.Name
    $key = ($name -replace '[^A-Za-z0-9]', '_').ToUpper()
    $dev = $default
    if ($npuModels -contains $name -and $npus.Count -gt 0) { $dev = 'NPU' }
    $cfg = @{ name = $name; base_path = $_.FullName; target_device = $dev }
    $shape = [Environment]::GetEnvironmentVariable("OVMS_SHAPE_$key")
    if ($shape) { $cfg.shape = $shape }
    $nireq = [Environment]::GetEnvironmentVariable("OVMS_NIREQ_$key")
    if ($nireq) { $cfg.nireq = [int]$nireq }
    Write-Host "ovms-start: model $name -> $dev $(if ($shape) { "shape $shape" })"
    @{ config = $cfg }
}
@{ model_config_list = @($models) } | ConvertTo-Json -Depth 6 | Set-Content -Encoding ascii C:\ovms\config.json

& C:\ovms\ovms.exe --config_path C:\ovms\config.json --port 9000 --rest_port 8000 --log_level INFO
exit $LASTEXITCODE
