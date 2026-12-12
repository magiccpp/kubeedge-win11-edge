$env:CONTAINERD_NAMESPACE='k8s.io'
"now $(Get-Date -Format T)"
crictl pods 2>&1 | Out-String -Width 200
"--- HNS networks"
Get-HnsNetwork | ForEach-Object { "{0} type={1} id={2} subnets={3} state={4} flags={5}" -f $_.Name,$_.Type,$_.ID,(($_.Subnets | ForEach-Object { $_.AddressPrefix }) -join ','),$_.State,$_.Flags }
"--- NetNat"; Get-NetNat | ft -a Name,InternalIPInterfaceAddressPrefix,Active | Out-String
"--- adapters"; Get-NetAdapter -IncludeHidden | Where-Object { $_.Name -match 'vEthernet|nat|Ethernet' } | ft -a Name,Status,InterfaceDescription | Out-String -Width 200
"--- vmswitch"; try { Get-VMSwitch | ft -a Name,SwitchType | Out-String } catch { "Get-VMSwitch: $($_.Exception.Message)" }
"--- hns service"; Get-Service hns,vmcompute,winnat -ErrorAction SilentlyContinue | ft -a Name,Status,StartType | Out-String
"--- last sandbox errors"
Get-Content C:\var\log\kubeedge\edgecore.log -Tail 400 | Where-Object { $_ -match 'RunPodSandbox from runtime service failed' } | Select-Object -Last 2 | ForEach-Object { $_.Substring(0,[Math]::Min(600,$_.Length)) }
"--- cni conf"; Get-ChildItem 'C:\Program Files\containerd\cni\conf' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName; Get-Content $_.FullName }
