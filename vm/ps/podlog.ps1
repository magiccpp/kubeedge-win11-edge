param([string]$Name = 'edgeapp', [int]$Tail = 25)
$cd = 'C:\Program Files\containerd'; $env:CRI_CONFIG_FILE = "$cd\crictl.yaml"
cmd /c "`"$cd\crictl.exe`" ps -a --name $Name 2>&1" | Select-Object -First 6
$id = (cmd /c "`"$cd\crictl.exe`" ps -a --name $Name -q 2>nul" | Select-Object -First 1)
if ($id) { "--- logs $id"; cmd /c "`"$cd\crictl.exe`" logs --tail $Tail $id 2>&1" }
