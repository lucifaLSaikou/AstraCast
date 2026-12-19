param(
    [string]$RunId = ""
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot "env.ps1")

$relIos = Join-Path $root "releases\ios"
$distDir = Join-Path $root "dist"
New-Item -ItemType Directory -Force -Path $relIos, $distDir | Out-Null

if ([string]::IsNullOrWhiteSpace($RunId)) {
    $runs = gh run list --workflow="build-all.yml" --limit 5 --json databaseId,status | ConvertFrom-Json
    foreach ($r in $runs) {
        if ($r.status -ne "completed") { continue }
        $arts = gh api "repos/lucifaLSaikou/AstraCast/actions/runs/$($r.databaseId)/artifacts" | ConvertFrom-Json
        if ($arts.artifacts | Where-Object { $_.name -eq "astracast-ios-ipa" }) {
            $RunId = "$($r.databaseId)"
            break
        }
    }
}
if ([string]::IsNullOrWhiteSpace($RunId)) {
    throw "No completed GitHub Actions run containing astracast-ios-ipa found."
}

Write-Host "Fetching astracast-ios-ipa from run $RunId ..."
$arts = gh api "repos/lucifaLSaikou/AstraCast/actions/runs/$RunId/artifacts" | ConvertFrom-Json
$ipaArt = $arts.artifacts | Where-Object { $_.name -eq "astracast-ios-ipa" } | Select-Object -First 1
if (-not $ipaArt) { throw "Artifact astracast-ios-ipa not found in run $RunId" }

$tok = gh auth token
$hdrs = & curl.exe -sI -H "Authorization: Bearer $tok" -H "Accept: application/vnd.github+json" $ipaArt.archive_download_url
$signedUrl = ($hdrs | Select-String -Pattern '^location:\s*(.+)$' | Select-Object -First 1).Matches.Groups[1].Value.Trim()
if (-not $signedUrl) { throw "Failed to resolve artifact redirect URL" }

$blobHdrs = & curl.exe -sI $signedUrl
$totalLen = [int64](($blobHdrs | Select-String -Pattern '^content-length:\s*(\d+)' | Select-Object -First 1).Matches.Groups[1].Value)
Write-Host "Downloading $totalLen bytes via 8 parallel Range streams..."

$partDir = Join-Path $distDir "parts"
Remove-Item -Recurse -Force $partDir -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $partDir | Out-Null

$n = 8
$chunk = [math]::Ceiling($totalLen / $n)
$procs = @()
for ($i = 0; $i -lt $n; $i++) {
    $start = $i * $chunk
    $end = [math]::Min($totalLen - 1, ($i + 1) * $chunk - 1)
    $partFile = Join-Path $partDir "p$i.bin"
    $procs += Start-Process -FilePath "curl.exe" -ArgumentList "-fsSL", "--retry", "3", "-r", "$start-$end", "-o", $partFile, $signedUrl -NoNewWindow -PassThru
}
$procs | Wait-Process
foreach ($p in $procs) {
    if ($p.ExitCode -ne 0) { throw "Range chunk download failed (exit $($p.ExitCode))" }
}

$zipOut = Join-Path $distDir "astracast-ios-ipa.zip"
$outFs = [System.IO.File]::Create($zipOut)
try {
    for ($i = 0; $i -lt $n; $i++) {
        $b = [System.IO.File]::ReadAllBytes((Join-Path $partDir "p$i.bin"))
        $outFs.Write($b, 0, $b.Length)
    }
} finally {
    $outFs.Close()
}
Remove-Item -Recurse -Force $partDir -ErrorAction SilentlyContinue

& tar.exe -xf $zipOut -C $distDir
Copy-Item -Force (Join-Path $distDir "AstraCast-unsigned.ipa") (Join-Path $relIos "AstraCast-ios-unsigned.ipa")
Remove-Item -Force $zipOut -ErrorAction SilentlyContinue
Get-Item (Join-Path $relIos "AstraCast-ios-unsigned.ipa") | Select-Object FullName,Length,LastWriteTime
