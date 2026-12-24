# Run from the repository root with PowerShell 7. All artifacts stay under _build.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$manifest = Get-Content -Raw moon.mod
foreach ($expected in @(
    'name = "chihuan373/MoonRSocket"',
    'license = "Apache-2.0"',
    'readme = "README.mbt.md"',
    'repository = "https://github.com/chihuan373/MoonRSocket"'
)) {
    if (!$manifest.Contains($expected)) { throw "Missing module field $expected" }
}
if ($manifest -notmatch '(?m)^version = "([^"]+)"') { throw 'Missing version' }
$version = $Matches[1]

$docs = Get-Item README.md, README.mbt.md, docs/*.md, tests/interop/README.md
foreach ($doc in $docs) {
    foreach ($link in [regex]::Matches((Get-Content -Raw $doc), '\]\(([^)#\s]+)')) {
        $target = $link.Groups[1].Value
        if ($target -match '^https?://') { continue }
        if (!(Test-Path -LiteralPath (Join-Path $doc.DirectoryName $target))) {
            throw "Broken path in $doc -> $target"
        }
    }
}
$rows = @(Get-Content docs/conformance.md | Where-Object { $_ -match '^\| \[L\d+' })
if ($rows.Count -lt 34) { throw 'Incomplete conformance table' }
foreach ($row in $rows) {
    if ($row -notmatch '\]\(\.\./([^()]+test\.mbt)\)') { throw "No test linked in $row" }
    if (!(Select-String -Path $Matches[1] -Pattern '^(async )?test "' -Quiet)) {
        throw "Missing test cases in $row"
    }
}

moon package --list
$zip = Get-Item "_build/publish/chihuan373-MoonRSocket-$version.zip"
$workspace = Join-Path (Resolve-Path _build) ("consumer-" + [guid]::NewGuid().ToString('N'))
$archive = [IO.Compression.ZipFile]::OpenRead($zip.FullName)
try {
    $paths = $archive.Entries.FullName
    foreach ($path in $paths) {
        if ($path -match '(^|/)(\.|_build|target/)|\\|:|(?i)\.(pem|key|env|zip|exe|jar)$' -or
            !(Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Unexpected package entry $path"
        }
    }
    foreach ($file in 'LICENSE','moon.mod','README.mbt.md','wire/frame.mbt','tcp/connection.mbt','session.mbt') {
        if ($paths -cnotcontains $file) { throw "Missing $file" }
    }
    Write-Output "Package $version contains $($paths.Count) files. Checked $($rows.Count) protocol rows."
} finally {
    $archive.Dispose()
}
Expand-Archive -LiteralPath $zip.FullName -DestinationPath "$workspace/lib"
New-Item -ItemType Directory "$workspace/app" | Out-Null
Push-Location $workspace
try {
    @"
name = "local/consumer"
version = "0.1.0"
import {
  "chihuan373/MoonRSocket@$version",
}
"@ | Set-Content -Encoding utf8NoBOM app/moon.mod
    Copy-Item lib/examples/market/moon.pkg, lib/examples/market/main.mbt app
    'members = ["./app", "./lib"]' | Set-Content -Encoding utf8NoBOM moon.work
    Set-Location app
    moon run --target wasm --deny-warn .
} finally {
    Pop-Location
}
