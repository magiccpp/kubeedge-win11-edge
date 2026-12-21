# Shows the certificate-related lines of edgecore.yaml (token value hidden).
$i = 0
Get-Content C:\etc\kubeedge\config\edgecore.yaml | ForEach-Object { $i++
    if ($_ -match 'tls|Cert|token|rotate|httpServer|edgeHub:|edgeStream:|websocket:|quic:|^\s*enable:|server:') {
        "{0,4}: {1}" -f $i, ($_ -replace '(token:\s*)[^"''\s].*', '$1<hidden, non-empty>') } }
