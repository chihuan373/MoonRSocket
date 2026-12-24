$ErrorActionPreference='Stop'
Set-Location (Join-Path $PSScriptRoot '..')
moon build --release --target native --deny-warn bench
if ($LASTEXITCODE) {throw 'build'}
$exe=(Resolve-Path '_build/native/release/build/bench/bench.exe').Path
$proc=Start-Process -FilePath $exe -WindowStyle Hidden -RedirectStandardOutput "$PWD\_build\bench.txt" -RedirectStandardError "$PWD\_build\bench.err" -PassThru
$peak=0L
$samples=@()
while(!$proc.HasExited){
 $proc.Refresh()
 $peak=[math]::Max($peak,[long]$proc.PeakWorkingSet64)
 $samples+=$proc.WorkingSet64
 Start-Sleep -Milliseconds 15
}
$proc.WaitForExit()
Get-Content _build/bench.err
if($proc.ExitCode){throw 'benchmark failed'}
Get-Content _build/bench.txt
"PeakWorkingSetBytes=$peak Samples=$($samples.Count) FirstSteady=$($samples[2]) Last=$($samples[-1])"
