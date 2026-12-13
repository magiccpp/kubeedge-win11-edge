$ErrorActionPreference='SilentlyContinue'
"== OS"; (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion') | % { "$($_.ProductName) $($_.EditionID) $($_.DisplayVersion) $($_.CurrentBuild).$($_.UBR)" }
"== CPU/RAM"; (Get-CimInstance Win32_Processor).Name; "{0:n1} GB" -f ((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory/1GB); (Get-CimInstance Win32_ComputerSystem) | % { "$($_.Manufacturer) $($_.Model)" }
"== GPU"; Get-CimInstance Win32_VideoController | % { "$($_.Name) | drv $($_.DriverVersion) | $($_.PNPDeviceID) | $($_.Status)" }
"== NPU/other"; Get-PnpDevice -PresentOnly | ? { $_.FriendlyName -match 'AI Boost|\bNPU\b|Neural' } | % { "$($_.FriendlyName) $($_.Class) $($_.Status)" }
"== Features"; Get-WindowsOptionalFeature -Online | ? { $_.FeatureName -match '^Containers$|Hyper-V-All$|VirtualMachinePlatform|HypervisorPlatform' } | % { "$($_.FeatureName) $($_.State)" }
"== Disk"; Get-PSDrive -PSProvider FileSystem | % { "$($_.Name): free {0:n0} GB" -f ($_.Free/1GB) }
"== Net"; Get-NetIPAddress -AddressFamily IPv4 | ? { $_.IPAddress -notmatch '^127|^169' } | % { "$($_.InterfaceAlias) $($_.IPAddress)/$($_.PrefixLength)" }
"== Existing"; Get-Service containerd,edgecore,docker,com.docker.service,WslService,hns,vmcompute | % { "$($_.Name) $($_.Status) $($_.StartType)" }
Get-Command docker,nerdctl,wsl | % { $_.Source }
"== OpenCL"; Test-Path C:\Windows\System32\OpenCL.dll
"== Reach"; foreach($p in 10000,10002,5005){ "$p " + (Test-NetConnection 192.168.4.51 -Port $p -WarningAction SilentlyContinue).TcpTestSucceeded }
"== Pending reboot"; Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
"== Defender/others"; (Get-MpComputerStatus).RealTimeProtectionEnabled
