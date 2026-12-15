# Last lines of the device plugin output. usage: plugintail.ps1 [lines]
param([int]$Lines = 3)
Get-Content (Join-Path 'C:\var\log\kubeedge' ('device-plugin' + '.log')) -Tail $Lines
