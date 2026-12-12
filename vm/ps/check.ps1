hostname
(Get-CimInstance Win32_OperatingSystem).Caption
"build " + [Environment]::OSVersion.Version.Build + "." + (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
"setup.done: " + (Test-Path C:\setup.done)
"boot: " + (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
"Containers: " + (Get-WindowsOptionalFeature -Online -FeatureName Containers).State
"Hyper-V: " + (Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V).State
foreach ($p in 10000,10002,5005) { "port ${p}: " + (Test-NetConnection 192.168.4.51 -Port $p -WarningAction SilentlyContinue).TcpTestSucceeded }
"RAM GB: " + [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory/1GB,1) + "  cores: " + [Environment]::ProcessorCount
Get-CimInstance Win32_VideoController | ForEach-Object { "video: " + $_.Name }
Get-ChildItem C:\ke | ForEach-Object Name
