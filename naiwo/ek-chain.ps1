# Exports the manufacturer CA certificates Windows read from the TPM (registry store) as PEM:
# C:\ke\spire\endorsement-ca.pem. Public data; needed by the SPIRE server and the DevID CA.
$base = 'HKLM:\SYSTEM\CurrentControlSet\Services\TPM\WMI\Endorsement\IntermediateCACertStore\Certificates'
$pem = ''
foreach ($k in Get-ChildItem $base) {
    $blob = (Get-ItemProperty $k.PSPath).Blob
    for ($i = 0; $i -lt $blob.Length - 4; $i++) {
        if ($blob[$i] -eq 0x30 -and $blob[$i + 1] -eq 0x82) {
            $len = 4 + $blob[$i + 2] * 256 + $blob[$i + 3]
            if ($i + $len -le $blob.Length) {
                try {
                    $c = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, [byte[]]$blob[$i..($i + $len - 1)])
                    "$($c.Thumbprint)  $($c.Subject)  <-  $($c.Issuer)  until $($c.NotAfter.ToString('yyyy-MM-dd'))"
                    $pem += "-----BEGIN CERTIFICATE-----`n" + [Convert]::ToBase64String($c.RawData, 'InsertLineBreaks') + "`n-----END CERTIFICATE-----`n"
                    break
                } catch {}
            }
        }
    }
}
[IO.File]::WriteAllText('C:\ke\spire\endorsement-ca.pem', $pem)
"written C:\ke\spire\endorsement-ca.pem"
