# edgeapp: tiny HTTP service for the KubeEdge Windows edge tests.
#   GET /            -> version, host, uptime, request count
#   GET /burn?ms=N   -> burn CPU for N ms (load test)
#   GET /alloc?mb=N  -> hold N MB extra memory until /free
$ErrorActionPreference = 'Stop'
$version = $env:APP_VERSION
$start = Get-Date
$count = 0
$hold = New-Object System.Collections.ArrayList
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add('http://+:8080/')
$listener.Start()
Write-Host "$(Get-Date -Format o) edgeapp $version started on $env:COMPUTERNAME"
while ($true) {
    $ctx = $listener.GetContext()
    $count++
    $path = $ctx.Request.Url.AbsolutePath
    $q = $ctx.Request.QueryString
    $extra = ''
    try {
        if ($path -eq '/burn') {
            $ms = [int]$q['ms']; if ($ms -le 0) { $ms = 100 }
            $sw = [Diagnostics.Stopwatch]::StartNew(); $x = 0.0
            while ($sw.ElapsedMilliseconds -lt $ms) { $x += [Math]::Sqrt($sw.ElapsedTicks) }
            $extra = "burned=${ms}ms"
        } elseif ($path -eq '/alloc') {
            $mb = [int]$q['mb']; if ($mb -le 0) { $mb = 10 }
            $buf = New-Object byte[] ($mb * 1MB); for ($i = 0; $i -lt $buf.Length; $i += 4096) { $buf[$i] = 1 }
            [void]$hold.Add($buf); $extra = "held=$($hold.Count) blocks"
        } elseif ($path -eq '/free') {
            $hold.Clear(); [GC]::Collect(); $extra = 'freed'
        }
    } catch { $extra = "error=$($_.Exception.Message)" }
    $ws = [int]((Get-Process -Id $PID).WorkingSet64 / 1MB)
    $body = "version=$version host=$env:COMPUTERNAME uptime_s=$([int]((Get-Date) - $start).TotalSeconds) requests=$count ws_mb=$ws $extra`n"
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    $ctx.Response.ContentType = 'text/plain'
    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $ctx.Response.Close()
    if ($count % 500 -eq 0) { Write-Host "$(Get-Date -Format o) requests=$count ws_mb=$ws" }
}
