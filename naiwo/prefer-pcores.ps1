# Hybrid CPUs (P+E cores): under the Balanced plan Windows runs container/service work on the E-cores.
# Set the heterogeneous scheduling policy to "prefer performant processors" (2). -Revert restores "automatic" (5).
param([switch]$Revert)
$v = if ($Revert) { 5 } else { 2 }
"before:"; powercfg /qh scheme_current sub_processor SCHEDPOLICY | Select-String 'Current AC'; powercfg /qh scheme_current sub_processor SHORTSCHEDPOLICY | Select-String 'Current AC'
foreach ($s in 'SCHEDPOLICY','SHORTSCHEDPOLICY') { powercfg /setacvalueindex scheme_current sub_processor $s $v; powercfg /setdcvalueindex scheme_current sub_processor $s $v }
powercfg /setactive scheme_current
"after:"; powercfg /qh scheme_current sub_processor SCHEDPOLICY | Select-String 'Current AC'; powercfg /qh scheme_current sub_processor SHORTSCHEDPOLICY | Select-String 'Current AC'
