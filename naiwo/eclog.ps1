param([string]$Pattern = 'ContainerPath', [int]$Last = 2)
Select-String -Path C:\var\log\kubeedge\edgecore.log -Pattern $Pattern | Select-Object -Last $Last | ForEach-Object { $_.Line.Substring(0, [Math]::Min(600, $_.Line.Length)) }
"--- containerd config: runtimes"
Select-String -Path 'C:\Program Files\containerd\config.toml' -Pattern 'runtimes\.|base_runtime_spec|runtime_type|default_runtime_name|SandboxIsolation|container_annotations|cdi' | ForEach-Object { "{0,4}: {1}" -f $_.LineNumber, $_.Line.TrimEnd() }
