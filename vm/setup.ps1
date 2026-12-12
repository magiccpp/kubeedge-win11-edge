# First-logon bootstrap for the win11-edge VM (runs once from the config CD).
# Installs OpenSSH Server from the bundled zip, authorizes nuc2's key, copies the
# KubeEdge/containerd payload to C:\ke, enables the Containers feature and reboots.
$ErrorActionPreference = 'Continue'
Start-Transcript -Path C:\setup.log -Append | Out-Null
$src = Split-Path -Parent $MyInvocation.MyCommand.Path

# OpenSSH Server
Expand-Archive "$src\OpenSSH-Win64.zip" 'C:\Program Files' -Force
if (Test-Path 'C:\Program Files\OpenSSH') { Remove-Item 'C:\Program Files\OpenSSH' -Recurse -Force }
Rename-Item 'C:\Program Files\OpenSSH-Win64' 'OpenSSH'
& powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\Program Files\OpenSSH\install-sshd.ps1'
New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
New-Item -ItemType Directory -Force C:\ProgramData\ssh | Out-Null
Copy-Item "$src\authorized_keys" C:\ProgramData\ssh\administrators_authorized_keys -Force
icacls C:\ProgramData\ssh\administrators_authorized_keys /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
New-Item -Path HKLM:\SOFTWARE\OpenSSH -Force | Out-Null
New-ItemProperty -Path HKLM:\SOFTWARE\OpenSSH -Name DefaultShell -Value 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -PropertyType String -Force | Out-Null
Set-Service sshd -StartupType Automatic
Start-Service sshd

# Payload and housekeeping
Copy-Item "$src\payload" C:\ke -Recurse -Force
powercfg /change standby-timeout-ac 0
powercfg /change monitor-timeout-ac 0
powercfg /hibernate off

# Windows containers (process isolation needs only Containers; Hyper-V is for the RAM comparison)
Enable-WindowsOptionalFeature -Online -FeatureName Containers -All -NoRestart
# Hyper-V is NOT enabled: its "Default Switch" takes a random 172.x /20 at every boot, which can
# collide with the pod network. Enable it only for Hyper-V isolated containers:
# Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All -NoRestart

'bootstrap done' | Out-File C:\setup.done
Stop-Transcript | Out-Null
Restart-Computer -Force
