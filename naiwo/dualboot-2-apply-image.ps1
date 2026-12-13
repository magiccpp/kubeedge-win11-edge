# Dual-boot install of Windows 11 Enterprise LTSC (evaluation) next to the running Windows:
# shrink C:, new partition, apply the image with DISM, inject exported drivers, answer file, boot entry.
$ErrorActionPreference='Stop'
$sizeGB = 120
if (Get-Volume -FileSystemLabel LTSC -ErrorAction SilentlyContinue) { throw 'a volume labelled LTSC already exists' }

"== fast startup off (a hibernated volume must not be mounted by the other installation)"
Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' HiberbootEnabled 0

"== shrink C: by $sizeGB GB"
$c = Get-Partition -DriveLetter C
Resize-Partition -DriveLetter C -Size ($c.Size - $sizeGB*1GB)
$p = New-Partition -DiskNumber $c.DiskNumber -UseMaximumSize -DriveLetter W
Format-Volume -DriveLetter W -FileSystem NTFS -NewFileSystemLabel LTSC -Confirm:$false | Out-Null
Get-Partition -DiskNumber $c.DiskNumber | Sort-Object Offset | % { "p$($_.PartitionNumber) [$($_.DriveLetter)] {0:n1}GB $($_.Type)" -f ($_.Size/1GB) }

"== apply image"
$m = Mount-DiskImage C:\ke\win11-ltsc-eval.iso -PassThru; $l = ($m | Get-Volume).DriveLetter
dism /Apply-Image /ImageFile:${l}:\sources\install.wim /Index:1 /ApplyDir:W:\ | Select-Object -Last 2
if ($LASTEXITCODE -ne 0) { throw "apply-image failed $LASTEXITCODE" }
Dismount-DiskImage C:\ke\win11-ltsc-eval.iso | Out-Null

"== drivers"
dism /Image:W:\ /Add-Driver /Driver:C:\ke\drivers /Recurse | Select-String 'successfully|Error|failed' | Select-Object -Last 20
"driver exit $LASTEXITCODE"

"== answer file and setup files"
$chars = [char[]]'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
$bytes = New-Object byte[] 20; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$pw = -join ($bytes | % { $chars[$_ % $chars.Length] })
[IO.File]::WriteAllText('C:\ke\ltsc-password.txt', $pw)
icacls C:\ke\ltsc-password.txt /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
New-Item -ItemType Directory -Force W:\Windows\Panther | Out-Null
(Get-Content C:\ke\ltsc-setup\unattend.xml -Raw).Replace('@@PASSWORD@@', $pw) | Set-Content W:\Windows\Panther\unattend.xml -Encoding UTF8
Copy-Item C:\ke\ltsc-setup W:\ke-setup -Recurse -Force
Remove-Item W:\ke-setup\unattend.xml
"setup files: " + (Get-ChildItem W:\ke-setup -Recurse -File).Count

"== boot entry (existing default kept)"
bcdboot W:\Windows /d | Select-Object -Last 1
$txt = bcdedit /enum osloader | Out-String
$id = ($txt -split '(?m)^Windows Boot Loader' | ? { $_ -match 'partition=W:' } | % { [regex]::Match($_,'identifier\s+(\{[^}]+\})').Groups[1].Value } | Select-Object -First 1)
if (-not $id) { throw 'new boot entry not found' }
bcdedit /set $id description 'Windows 11 LTSC (lab)' | Out-Null
bcdedit /bootsequence $id | Out-Null
$id | Out-File C:\ke\ltsc-bcd-id.txt
"new entry $id, one-time next boot"
bcdedit /enum | Select-String 'identifier|description|^default|bootsequence|timeout'
"STAGE B DONE"
