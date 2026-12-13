$ErrorActionPreference='SilentlyContinue'
"== disks"; Get-Disk | % { "$($_.Number) $($_.FriendlyName) $($_.PartitionStyle) {0:n0}GB bus=$($_.BusType)" -f ($_.Size/1GB) }
"== partitions"; Get-Partition | % { "d$($_.DiskNumber) p$($_.PartitionNumber) $($_.DriveLetter) {0:n1}GB $($_.Type) $($_.GptType)" -f ($_.Size/1GB) }
"== volumes"; Get-Volume | % { "$($_.DriveLetter) $($_.FileSystemLabel) $($_.FileSystem) {0:n0}/{1:n0}GB" -f ($_.SizeRemaining/1GB),($_.Size/1GB) }
"== shrink"; $s=Get-PartitionSupportedSize -DriveLetter C; "min {0:n0}GB max {1:n0}GB" -f ($s.SizeMin/1GB),($s.SizeMax/1GB)
"== bitlocker"; manage-bde -status C: | Select-String 'Conversion Status|Protection Status|Percentage|Key Protectors' -Context 0,2
"== firmware"; $env:firmware_type; Confirm-SecureBootUEFI
"== bcd"; bcdedit /enum | Select-String 'identifier|description|device|path|timeout|default'
"== fast startup"; (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power').HiberbootEnabled
"== users logged on"; quser 2>&1
