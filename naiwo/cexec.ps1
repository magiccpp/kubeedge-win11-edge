# cexec.ps1 <container-name> : runs C:\ke\incont.ps1 inside the named container
param([string]$Name='ovms')
$env:PATH += ';C:\Program Files\containerd'
$id = (crictl ps --name $Name -q | Select-Object -First 1)
$enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-Content C:\ke\incont.ps1 -Raw)))
crictl exec $id powershell -NoProfile -EncodedCommand $enc
