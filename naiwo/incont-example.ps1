$ErrorActionPreference='SilentlyContinue'; $ProgressPreference='SilentlyContinue'
$icd = Get-ChildItem C:\Windows\System32\HostDriverStore\FileRepository -Recurse -Filter igdrcl64.dll | Select-Object -First 1
New-Item 'HKLM:\SOFTWARE\Khronos\OpenCL\Vendors' -Force | Out-Null
New-ItemProperty 'HKLM:\SOFTWARE\Khronos\OpenCL\Vendors' -Name $icd.FullName -Value 0 -PropertyType DWord -Force | Out-Null
$env:PATH = "C:\ovms;C:\ovms\python;$env:PATH"; $env:PYTHONHOME='C:\ovms\python'
foreach ($dev in 'GPU.0','GPU.1') {
  Remove-Item C:\ovms\t.log,C:\ovms\t.err
  $p = Start-Process C:\ovms\ovms.exe -ArgumentList '--model_name','m','--model_path','C:\models\mobilenet','--target_device',$dev,'--port','9100','--rest_port','8100','--log_level','DEBUG' -RedirectStandardOutput C:\ovms\t.log -RedirectStandardError C:\ovms\t.err -PassThru -NoNewWindow
  Start-Sleep 25
  "=== $dev"
  Get-Content C:\ovms\t.log | Select-String 'Available devices|AVAILABLE_DEVICES|AVAILABLE"|rror' | Select-Object -First 5 | % { $l=$_.Line; $i=$l.IndexOf('AVAILABLE_DEVICES'); if ($i -gt 0) { $l.Substring($i,[Math]::Min(60,$l.Length-$i)) } else { $l.Substring(0,[Math]::Min(200,$l.Length)) } }
  $l = (Get-Content C:\ovms\t.log | Select-String 'compiled model: m' | Select-Object -First 1).Line
  foreach ($k in 'DEVICE_ID','INFERENCE_PRECISION_HINT','FULL_DEVICE_NAME') { if ($l -match ($k + ": ([^,}]+)")) { "  $k = $($Matches[1])" } }
  "  modules: " + (((Get-Process -Id $p.Id).Modules | ? { $_.ModuleName -match 'igdrcl|nvopencl' } | % ModuleName) -join ',')
  Stop-Process -Id $p.Id -Force; Start-Sleep 2
}
