"restarting edgecore at $(Get-Date -Format T)"; Restart-Service edgecore; Start-Sleep 20; "edgecore=$((Get-Service edgecore).Status)"
