Get-Content C:\ke\wu.log -Tail 20
"task: " + (Get-ScheduledTask lab-wu).State
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
"build: $($cv.CurrentBuild).$($cv.UBR)"
"rebootPending: " + (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
"now: " + (Get-Date -Format s)
$d = Get-ChildItem C:\Windows\SoftwareDistribution\Download -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum
"download dir MB: " + [int]($d.Sum/1MB)
Get-Process TiWorker,TrustedInstaller,wuauclt,MoUsoCoreWorker -ErrorAction SilentlyContinue | Select-Object Name,CPU,@{n='WS_MB';e={[int]($_.WS/1MB)}} | Format-Table -AutoSize
