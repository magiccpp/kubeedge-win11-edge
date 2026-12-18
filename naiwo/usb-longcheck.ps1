# Evidence for a long camera run: process trend of the grabber from the monitor file, uptime,
# sleep/resume and USB-related entries in the System event log.
param([int]$Days = 3)
$since = (Get-Date).AddDays(-$Days)
"boot      : $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime)"
$mon = 'C:\ke\mon.csv'
if (Test-Path $mon) {
    "mon.csv   : $((Get-Item $mon).Length / 1MB) MB, header: $(Get-Content $mon -TotalCount 1)"
    $rows = Import-Csv $mon | Where-Object { $_.PSObject.Properties.Value -match 'camgrab-usb' }
    "rows for camgrab-usb: $($rows.Count)"
    if ($rows.Count) {
        $step = [math]::Max(1, [int]($rows.Count / 12))
        for ($i = 0; $i -lt $rows.Count; $i += $step) { ($rows[$i].PSObject.Properties.Value -join ',') }
        ($rows[-1].PSObject.Properties.Value -join ',')
    }
}
"--- System events (sleep/resume, USB, PnP) since $since"
Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since } -ErrorAction SilentlyContinue |
    Where-Object { $_.ProviderName -match 'USB|WinUSB|Kernel-PnP|Kernel-Power|Power-Troubleshooter|UCX|xhci' -or ($_.Level -le 2 -and $_.Message -match 'USB|2676') } |
    Group-Object ProviderName, Id | Sort-Object Count -Descending | Select-Object -First 15 |
    ForEach-Object { "{0,5}  {1}  last {2:MM-dd HH:mm}  {3}" -f $_.Count, $_.Name, $_.Group[0].TimeCreated, (($_.Group[0].Message -split "`n")[0]) }
