$ErrorActionPreference='SilentlyContinue'
(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion') | % { "$($_.EditionID) $($_.DisplayVersion) $($_.CurrentBuild).$($_.UBR)" }
Get-CimInstance Win32_VideoController | % { "$($_.Name) | drv $($_.DriverVersion) | $($_.Status)" }
Get-PnpDevice -PresentOnly | ? { $_.Status -ne 'OK' } | % { "PROBLEM: $($_.FriendlyName) $($_.Class) $($_.Status) $($_.InstanceId)" }
Get-WindowsOptionalFeature -Online | ? { $_.FeatureName -match '^Containers$|Hyper-V-All$' } | % { "$($_.FeatureName) $($_.State)" }
Get-NetIPAddress -AddressFamily IPv4 | ? { $_.IPAddress -notmatch '^127|^169' } | % { "$($_.InterfaceAlias) $($_.IPAddress)" }
"opencl " + (Test-Path C:\Windows\System32\OpenCL.dll)
Get-Volume | ? DriveLetter | % { "$($_.DriveLetter) $($_.FileSystemLabel) {0:n0}GB free" -f ($_.SizeRemaining/1GB) }
"ke: " + ((Get-ChildItem C:\ke).Name -join ' ')
slmgr.vbs /dli 2>$null | Out-Null; (cscript //nologo C:\Windows\System32\slmgr.vbs /dli) -match 'License Status|remaining|Name'
foreach($p in 10000,5005){ "$p " + (Test-NetConnection 192.168.4.51 -Port $p -WarningAction SilentlyContinue).TcpTestSucceeded }
