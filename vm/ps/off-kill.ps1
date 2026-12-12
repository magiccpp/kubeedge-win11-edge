Get-Process ovms | ForEach-Object { "killing ovms.exe pid $($_.Id) at $(Get-Date -Format T)"; Stop-Process -Id $_.Id -Force }
