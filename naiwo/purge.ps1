$env:PATH += ';C:\Program Files\containerd'
Start-Sleep 20
crictl rmp -fa 2>&1 | Out-Null
ctr -n k8s.io images ls -q | % { ctr -n k8s.io images rm $_ 2>&1 | Out-Null }
for ($r=0; $r -lt 12; $r++) {
  $keys = @(ctr -n k8s.io snapshots ls | Select-Object -Skip 1 | % { ($_ -split '\s+')[0] } | ? { $_ })
  if ($keys.Count -eq 0) { break }
  foreach ($k in $keys) { ctr -n k8s.io snapshots rm $k 2>&1 | Out-Null }
}
"snapshots left: " + @(ctr -n k8s.io snapshots ls | Select-Object -Skip 1).Count
ctr -n k8s.io content ls -q | % { ctr -n k8s.io content rm $_ 2>&1 | Out-Null }
"snapshot dirs: " + @(Get-ChildItem 'C:\ProgramData\containerd\root\io.containerd.snapshotter.v1.windows\snapshots' -ErrorAction SilentlyContinue).Count
"pull start " + (Get-Date -Format T)
ctr -n k8s.io images pull --plain-http 192.168.4.51:5005/pause:3.10 2>&1 | Select-Object -Last 1
ctr -n k8s.io images pull --plain-http 192.168.4.51:5005/ovms:2026.5.1 2>&1 | Select-Object -Last 1
"pull end " + (Get-Date -Format T)
crictl images
"== smoke test"
ctr -n k8s.io run --rm 192.168.4.51:5005/ovms:2026.5.1 smoke cmd /c ver 2>&1 | Select-Object -Last 3
