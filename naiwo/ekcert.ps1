# Dumps the TPM's manufacturer EK certificate (C:\ke\spire\ek.cer) and shows what Windows knows about its chain.
$e = Get-TpmEndorsementKeyInfo
$c = $e.ManufacturerCertificates[0]
[IO.File]::WriteAllBytes('C:\ke\spire\ek.cer', $c.RawData)
"subject : $($c.Subject)"; "issuer  : $($c.Issuer)"; "sigalg  : $($c.SignatureAlgorithm.FriendlyName)"; "key     : $($c.PublicKey.Oid.FriendlyName) $($c.PublicKey.Key.KeySize)"
foreach ($x in $c.Extensions) { "ext $($x.Oid.Value) $($x.Oid.FriendlyName): " + (($x.Format($false)) -replace '\s+',' ').Substring(0, [math]::Min(300, (($x.Format($false)) -replace '\s+',' ').Length)) }
"--- stores"
Get-ChildItem Cert:\LocalMachine | Where-Object { $_.Name -match 'Tpm' } | ForEach-Object { "$($_.Name): $((Get-ChildItem $_.PSPath).Count) certs" }
$k = 'HKLM:\SYSTEM\CurrentControlSet\Services\TPM\WMI\Endorsement'
if (Test-Path $k) { Get-ChildItem $k -Recurse | ForEach-Object { $_.Name } }
"--- chain build"
$ch = New-Object System.Security.Cryptography.X509Certificates.X509Chain
$ch.ChainPolicy.RevocationMode = 'NoCheck'
[void]$ch.Build($c)
$ch.ChainElements | ForEach-Object { "  $($_.Certificate.Subject)  <-  $($_.Certificate.Issuer)" }
$ch.ChainStatus | ForEach-Object { "  status: $($_.Status)" }
