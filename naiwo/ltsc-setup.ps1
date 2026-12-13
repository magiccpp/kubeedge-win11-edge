# First-logon bootstrap of the LTSC installation on a physical dual-boot machine.
# OpenSSH Server from the bundled zip, authorized keys, payload to C:\ke, Containers feature, reboot.
$ErrorActionPreference = 'Continue'
Start-Transcript -Path C:\setup.log -Append | Out-Null
$src = 'C:\ke-setup'

Expand-Archive "$src\OpenSSH-Win64.zip" 'C:\Program Files' -Force
if (Test-Path 'C:\Program Files\OpenSSH') { Remove-Item 'C:\Program Files\OpenSSH' -Recurse -Force }
Rename-Item 'C:\Program Files\OpenSSH-Win64' 'OpenSSH'
& powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\Program Files\OpenSSH\install-sshd.ps1'
New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
New-Item -ItemType Directory -Force C:\ProgramData\ssh | Out-Null
Copy-Item "$src\authorized_keys" C:\ProgramData\ssh\administrators_authorized_keys -Force
icacls C:\ProgramData\ssh\administrators_authorized_keys /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
Set-Service sshd -StartupType Automatic
Start-Service sshd

Copy-Item "$src\payload" C:\ke -Recurse -Force
powercfg /change standby-timeout-ac 0
powercfg /change monitor-timeout-ac 0
powercfg /hibernate off

# Process isolation needs only the Containers feature (no Hyper-V, see README)
Enable-WindowsOptionalFeature -Online -FeatureName Containers -All -NoRestart

# Stay in this installation across reboots while the lab runs; set the default back when done.
bcdedit /default '{current}' | Out-Null
bcdedit /timeout 10 | Out-Null

'bootstrap done' | Out-File C:\setup.done
Stop-Transcript | Out-Null
Restart-Computer -Force
