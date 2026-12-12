# Removes the Hyper-V feature (not needed for process isolation). Needs a reboot afterwards.
"before:"; Get-WindowsOptionalFeature -Online | Where-Object { $_.FeatureName -match 'Hyper-V|^Containers$|HypervisorPlatform|VirtualMachinePlatform' } | ft -a FeatureName,State | Out-String
$r = Disable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -NoRestart
"disable Microsoft-Hyper-V-All: RestartNeeded=$($r.RestartNeeded)"
"after:"; Get-WindowsOptionalFeature -Online | Where-Object { $_.FeatureName -match 'Hyper-V|^Containers$' } | ft -a FeatureName,State | Out-String
