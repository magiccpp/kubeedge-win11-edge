# Syntax check of PowerShell scripts without running them:  psparse.ps1 <dir>
param([string]$Dir = 'C:\ke\parse')
Get-ChildItem $Dir -Filter *.ps1 | ForEach-Object {
    $err = $null; $tok = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tok, [ref]$err)
    if ($err) { "$($_.Name): $($err.Count) error(s)"; $err | Select-Object -First 3 | ForEach-Object { "   line $($_.Extent.StartLineNumber): $($_.Message)" } } else { "$($_.Name): ok" }
}
