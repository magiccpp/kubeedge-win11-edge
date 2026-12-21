# Who may read the node's key material and the EdgeCore configuration.
foreach ($f in 'C:\etc\kubeedge\certs\server.key', 'C:\etc\kubeedge\spire\server.key', 'C:\etc\kubeedge\config\edgecore.yaml',
               'C:\etc\kubeedge\config\edgecore.yaml.bak-token', 'C:\Program Files\spire\devid\devid.priv.blob', 'C:\Program Files\spire\conf\agent.conf',
               'C:\ke\spire\devid\devid.priv.blob') {
    if (Test-Path $f) { "$f"; (Get-Acl $f).Access | ForEach-Object { "    $($_.IdentityReference)  $($_.FileSystemRights)  $($_.AccessControlType)" } }
    else { "$f  (absent)" }
}
