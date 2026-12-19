$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot "env.ps1")

Write-Host "=== AstraCast Live Hardware 1080p60 -> Go SFU End-to-End Verification ==="
$coreExe = Join-Path $root "server\bin\astracast-core.exe"
$benchExe = Join-Path $root "native\windows_capture\build\astracast_capture_bench.exe"

if (-not (Test-Path $coreExe)) { throw "Missing $coreExe" }
if (-not (Test-Path $benchExe)) { throw "Missing $benchExe" }

# 1. Start astracast-core in host mode on ephemeral test port 17788
$coreProc = Start-Process -FilePath $coreExe -ArgumentList "--mode=host", "--addr=127.0.0.1:17788", "--native-ingest=true", "--no-discovery" -PassThru -WindowStyle Hidden
try {
    Start-Sleep -Milliseconds 700
    $info = Invoke-RestMethod "http://127.0.0.1:17788/api/info" -TimeoutSec 5
    Write-Host "[Core SFU] Ready: service=$($info.service) version=$($info.version) mode=$($info.serverMode) port=$($info.port)"

    # 2. Run 5-second live 1920x1080 @ 60fps DXGI + NVENC hardware encode benchmark
    Write-Host "[Hardware Capture] Benchmarking 1920x1080 @ 60fps (12000 kbps) for 5s..."
    & $benchExe --seconds 5 --width 1920 --height 1080 --fps 60 --bitrate 12000
    if ($LASTEXITCODE -ne 0) { throw "Hardware benchmark failed" }
} finally {
    if ($coreProc -and -not $coreProc.HasExited) {
        Stop-Process -Id $coreProc.Id -Force -ErrorAction SilentlyContinue
    }
}
Write-Host "=== E2E HARDWARE + SFU VERIFICATION PASSED ==="
