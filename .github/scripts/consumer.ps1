# Run in a fresh module outside this checkout. No workspace or path dependency.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$repo = (Resolve-Path "$PSScriptRoot/../..").Path
$dir = Join-Path ([IO.Path]::GetTempPath()) ("rsocket-user-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $dir | Out-Null
Push-Location $dir
try {
    @'
name = "consumer/market"
version = "0.1.0"
'@ | Set-Content -Encoding utf8NoBOM moon.mod
    Copy-Item -LiteralPath "$repo/examples/market/main.mbt", "$repo/examples/market/moon.pkg" -Destination .
    moon add chihuan373/MoonRSocket@0.1.0
    $installed = Join-Path $dir '.mooncakes/chihuan373/MoonRSocket'
    foreach ($package in '.', 'wire', 'tcp') {
        $interface = "$package/pkg.generated.mbti"
        $published = Get-Content -Raw -LiteralPath "$installed/$interface"
        $checkout = Get-Content -Raw -LiteralPath "$repo/$interface"
        if ($published.Replace("`r`n","`n") -cne $checkout.Replace("`r`n","`n")) {
            throw "The published interface differs from this checkout: $package"
        }
    }
    $expected = @('price=101','price=102','paused after 2','price=103','cancelled, active=0')
    foreach ($target in 'wasm','native') {
        $actual = @(moon run --target $target --deny-warn .)
        if (($actual -join '|') -cne ($expected -join '|')) {
            throw "Unexpected output for $target from the published package: $actual"
        }
        Write-Output "Mooncakes consumer ($target) passed: $actual"
    }
} finally {
    Pop-Location
}
