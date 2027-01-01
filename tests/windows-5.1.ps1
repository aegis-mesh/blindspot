# Run by Windows PowerShell 5.1, which is what an MDM starts on a managed PC: blindspot-fleet.ps1
# parses, its packed check unpacks to the bytes its SHA-256 names, and that check parses.
# Build it first with bash tools/gen.sh, then:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\windows-5.1.ps1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
if ($PSVersionTable.PSVersion.Major -ne 5) { Write-Output "FAIL: this is PowerShell $($PSVersionTable.PSVersion), not Windows PowerShell 5.1"; exit 1 }
$root = Split-Path -Parent $PSScriptRoot
$built = Join-Path $root 'blindspot-fleet.ps1'
$inside = [IO.Path]::GetTempFileName()
$failed = 0
function Check([string]$name, [bool]$good, [string]$why) {
  if ($good) { Write-Output "ok   $name" } else { Write-Output "FAIL $name $why"; $script:failed++ }
}
function Parse-Errors([string]$path) {
  $errors = $null
  [void][Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
  , @($errors)
}
try {
  $e = Parse-Errors $built
  Check 'blindspot-fleet.ps1 parses' ($e.Count -eq 0) "$($e | Select-Object -First 3)"
  $want = [regex]::Match([IO.File]::ReadAllText($built), "(?m)^\`$PackedSha = '([0-9a-f]{64})'").Groups[1].Value
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $got = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'tools\pack-check.ps1') -Unpack $built $inside
  $clock.Stop()
  Check 'the packed check unpacks to the bytes its SHA-256 names' ($want -ne '' -and $got -ceq $want) "want '$want', got '$got'"
  Write-Output "     unpacked in $([int]$clock.ElapsedMilliseconds) ms"
  $e = Parse-Errors $inside
  Check 'the check inside parses' ((Get-Item -LiteralPath $inside).Length -gt 0 -and $e.Count -eq 0) "$($e | Select-Object -First 3)"
} finally { Remove-Item -LiteralPath $inside -Force }
if ($failed) { exit 1 }
