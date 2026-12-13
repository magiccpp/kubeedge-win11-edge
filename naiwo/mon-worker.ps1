# Logs host and per-container CPU / memory every $Interval seconds to C:\ke\mon.csv.
# Variant with GPU rows (scope gpu: cpu_pct = busiest engine type of the adapter, mem_mb = ovms GPU memory).
# Runs as a SYSTEM scheduled task (lab-mon) so it survives SSH sessions and reboots.
param([int]$Interval = 30, [string]$Out = 'C:\ke\mon.csv')
$env:CONTAINERD_NAMESPACE = 'k8s.io'; $env:CRI_CONFIG_FILE = 'C:\Program Files\containerd\crictl.yaml'
$crictl = 'C:\Program Files\containerd\crictl.exe'
$ncpu = [Environment]::ProcessorCount
if (-not (Test-Path $Out)) { 'time,scope,name,cpu_pct,mem_mb,extra' | Set-Content $Out -Encoding ascii }
$adapters = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\DirectX' -ErrorAction SilentlyContinue | ForEach-Object { $p = Get-ItemProperty $_.PSPath
  if ($p.Description -and $p.Description -notmatch 'Basic Render') { [pscustomobject]@{ name = ($p.Description -replace '[,()]','' -replace ' ','_'); pat = ('luid_0x[0-9a-f]+_0x{0:x8}_' -f $p.AdapterLuid) } } } | Sort-Object name -Unique)
$prev = @{}; $prevT = Get-Date
$prevHost = (Get-CimInstance Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'")
while ($true) {
  Start-Sleep $Interval
  $now = Get-Date; $dt = ($now - $prevT).TotalSeconds; $prevT = $now; $ts = $now.ToString('s')
  $rows = @()
  try {
    $h = Get-CimInstance Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'"
    $idle = ($h.PercentProcessorTime - $prevHost.PercentProcessorTime) / [double]($h.Timestamp_Sys100NS - $prevHost.Timestamp_Sys100NS)
    $prevHost = $h
    $os = Get-CimInstance Win32_OperatingSystem
    $used = ($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1KB
    $commit = (Get-CimInstance Win32_PerfRawData_PerfOS_Memory).CommittedBytes / 1MB
    $rows += "$ts,host,total,{0:f1},{1:f0},commit_mb={2:f0}" -f ((1 - $idle) * 100), $used, $commit
    foreach ($p in 'containerd','containerd-shim-runhcs-v1','edgecore','win-accel-device-plugin','vmcompute','MsMpEng') {
      $g = Get-Process $p -ErrorAction SilentlyContinue
      if ($g) { $cpu = ($g | Measure-Object CPU -Sum).Sum; $ws = ($g | Measure-Object WS -Sum).Sum / 1MB
        $k = "p:$p"; $pc = if ($prev.ContainsKey($k)) { ($cpu - $prev[$k]) / $dt / $ncpu * 100 } else { 0 }; $prev[$k] = $cpu
        $rows += "$ts,hostproc,$p,{0:f1},{1:f0},private_mb={2:f0} n={3}" -f $pc, $ws, (($g | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB), @($g).Count }
    }
    $s = & $crictl stats -o json 2>$null | ConvertFrom-Json
    foreach ($c in $s.stats) {
      $name = $c.attributes.labels.'io.kubernetes.pod.name' -replace '-[a-z0-9]+-[a-z0-9]+$',''
      $cpu = [double]$c.cpu.usageCoreNanoSeconds.value / 1e9; $k = "c:$($c.attributes.id)"
      $pc = if ($prev.ContainsKey($k)) { ($cpu - $prev[$k]) / $dt / $ncpu * 100 } else { 0 }; $prev[$k] = $cpu
      $rows += "$ts,container,$name,{0:f1},{1:f0},id=$($c.attributes.id.Substring(0,8))" -f $pc, ([double]$c.memory.workingSetBytes.value / 1MB)
    }
    # private bytes per silo session (what the container really adds, shared image pages excluded)
    Get-Process | Where-Object { $_.SI -gt 1 } | Group-Object SI | ForEach-Object {
      $main = ($_.Group | Where-Object { $_.Name -in 'python','ovms','powershell','pause' } | Sort-Object WS -Descending | Select-Object -First 1).Name
      $cpu = ($_.Group | Measure-Object CPU -Sum).Sum; $k = "s:$($_.Name)"; $pc = if ($prev.ContainsKey($k)) { ($cpu - $prev[$k]) / $dt / $ncpu * 100 } else { 0 }; $prev[$k] = $cpu
      $rows += "$ts,session,si$($_.Name),{0:f1},{1:f0},procs=$($_.Count) main=$main ws_mb={2:f0}" -f $pc, (($_.Group | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB), (($_.Group | Measure-Object WS -Sum).Sum / 1MB) }
    # GPU: busiest engine type per adapter (all processes) and GPU memory of ovms.exe on that adapter
    $eng = (Get-Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction SilentlyContinue).CounterSamples
    $ov = Get-Process ovms -ErrorAction SilentlyContinue | Select-Object -First 1
    $gm = if ($ov) { (Get-Counter '\GPU Process Memory(*)\Shared Usage','\GPU Process Memory(*)\Dedicated Usage' -ErrorAction SilentlyContinue).CounterSamples | Where-Object { $_.InstanceName -match "pid_$($ov.Id)_" } } else { @() }
    foreach ($a in $adapters) {
      $best = $eng | Where-Object { $_.InstanceName -match $a.pat } | Group-Object { $_.InstanceName -replace '.*engtype_','' } |
        ForEach-Object { [pscustomobject]@{ t = $_.Name; v = ($_.Group | Measure-Object CookedValue -Sum).Sum } } | Sort-Object v -Descending | Select-Object -First 1
      $mem = ($gm | Where-Object { $_.InstanceName -match $a.pat } | Measure-Object CookedValue -Sum).Sum / 1MB
      $rows += "$ts,gpu,$($a.name),{0:f1},{1:f0},engine=$($best.t)" -f [double]$best.v, $mem
    }
  } catch { $rows += "$ts,error,mon,0,0,$($_.Exception.Message -replace ',',';')" }
  $rows | Add-Content $Out -Encoding ascii
}
