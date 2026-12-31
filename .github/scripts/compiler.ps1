# Enforce the compiler floor, independently of the moon package manager version.
$ErrorActionPreference = 'Stop'
$reported = (moonc -v 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $reported -notmatch '^v?(\d+\.\d+\.\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[\w.-]+)?(?:\s|$)') {
    throw "Cannot identify moonc version from $reported"
}
$core = [version]$Matches[1]
$pre = $Matches[2]
$minimum = [version]'1.0.0'
if ($core -lt $minimum -or ($core -eq $minimum -and $pre -and
    ($pre -notmatch '^rc(\d+)$' -or [int]$Matches[1] -lt 3))) {
    throw "MoonRSocket requires moonc 1.0.0-rc3 or newer. Found $reported"
}
Write-Output "Compiler verified: $reported"
