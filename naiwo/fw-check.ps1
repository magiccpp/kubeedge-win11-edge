# Is the test firewall rule of fw-block.ps1 gone?
$r = Get-NetFirewallRule -DisplayName 'ke-test-block' -ErrorAction SilentlyContinue
if ($r) { "test rule STILL PRESENT ($(@($r).Count))" } else { 'no test firewall rule' }
