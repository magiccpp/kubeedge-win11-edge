ctr -n k8s.io task kill -s SIGKILL dbg12 2>$null | Out-Null; ctr -n k8s.io c rm dbg12 2>$null | Out-Null
ctr -n k8s.io run -d 192.168.4.51:5005/ovms:2026.5.1 dbg12 cmd /c "ping -t 127.0.0.1 >nul" 2>&1 | Out-String
"--- dir"; ctr -n k8s.io task exec --exec-id a1 dbg12 cmd /c "dir /b C:\ovms & dir /b C:\models & dir /b C:\models\mobilenet C:\models\yolov5su" 2>&1 | Out-String
"--- ovms --version"; ctr -n k8s.io task exec --exec-id a2 dbg12 cmd /c "C:\ovms\ovms.exe --version & echo EXIT=%ERRORLEVEL%" 2>&1 | Out-String
"--- start.ps1 (25 s)"
$j = Start-Job { ctr -n k8s.io task exec --exec-id a3 dbg12 powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File C:\ovms\start.ps1 2>&1 | Out-String -Width 250 }
Wait-Job $j -Timeout 40 | Out-Null; Receive-Job $j | ForEach-Object { $_ }
"--- vc dlls"; ctr -n k8s.io task exec --exec-id a4 dbg12 cmd /c "dir /b C:\Windows\System32\vcruntime140*.dll C:\Windows\System32\msvcp140*.dll C:\Windows\System32\vcomp140.dll" 2>&1 | Out-String
ctr -n k8s.io task kill -s SIGKILL dbg12 2>$null | Out-Null; Start-Sleep 3; ctr -n k8s.io c rm dbg12 2>$null | Out-Null
