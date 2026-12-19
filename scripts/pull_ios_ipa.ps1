$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot "env.ps1")

$relIos = Join-Path $root "releases\ios"
$tmpDir = Join-Path $root "dist"
New-Item -ItemType Directory -Force -Path $relIos, $tmpDir | Out-Null

$run = gh run list --workflow="build-all.yml" --status=success --limit 1 --json databaseId | ConvertFrom-Json
if (-not $run -or $run.Count -eq 0) {
    throw "No successful GitHub Actions workflow run found."
}
$runId = $run[0].databaseId
Write-Host "Downloading astracast-ios-ipa from GitHub Actions run $runId ..."
Remove-Item -Force (Join-Path $tmpDir "AstraCast-unsigned.ipa") -ErrorAction SilentlyContinue
gh run download $runId -n astracast-ios-ipa -D $tmpDir
Copy-Item -Force (Join-Path $tmpDir "AstraCast-unsigned.ipa") (Join-Path $relIos "AstraCast-ios-unsigned.ipa")
Get-Item (Join-Path $relIos "AstraCast-ios-unsigned.ipa") | Select-Object FullName,Length
