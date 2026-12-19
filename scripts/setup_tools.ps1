$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$root = Split-Path -Parent $PSScriptRoot
$tools = Join-Path $root ".tools"
$dl = Join-Path $tools "downloads"
New-Item -ItemType Directory -Force -Path $dl, (Join-Path $tools "cache\gopath"), (Join-Path $tools "cache\gocache"), (Join-Path $tools "cache\gomodcache"), (Join-Path $tools "cache\pub"), (Join-Path $tools "cache\android-home"), (Join-Path $tools "cache\gradle") | Out-Null

function Download-And-Extract {
    param(
        [string]$Name,
        [string]$Url,
        [string]$ZipPath,
        [string]$ExtractDir
    )
    Write-Host "[$Name] Downloading $Url ..."
    & curl.exe -fL --retry 3 --retry-delay 2 -C - -o $ZipPath $Url
    if ($LASTEXITCODE -ne 0) { throw "Failed to download $Name from $Url" }
    Write-Host "[$Name] Extracting to $ExtractDir ..."
    New-Item -ItemType Directory -Force -Path $ExtractDir | Out-Null
    & tar.exe -xf $ZipPath -C $ExtractDir
    if ($LASTEXITCODE -ne 0) { throw "Failed to extract $Name" }
    Write-Host "[$Name] Done."
}

# 1. Go
if (-not (Test-Path (Join-Path $tools "go\bin\go.exe"))) {
    $goJson = Invoke-RestMethod "https://go.dev/dl/?mode=json" -TimeoutSec 20
    $goFile = $goJson[0].files | Where-Object { $_.os -eq "windows" -and $_.arch -eq "amd64" -and $_.kind -eq "archive" } | Select-Object -First 1
    $goUrl = "https://go.dev/dl/$($goFile.filename)"
    Download-And-Extract -Name "Go" -Url $goUrl -ZipPath (Join-Path $dl "go.zip") -ExtractDir $tools
}

# 2. Flutter
if (-not (Test-Path (Join-Path $tools "flutter\bin\flutter.bat"))) {
    $flJson = Invoke-RestMethod "https://storage.googleapis.com/flutter_infra_release/releases/releases_windows.json" -TimeoutSec 20
    $hash = $flJson.current_release.stable
    $rel = $flJson.releases | Where-Object { $_.hash -eq $hash } | Select-Object -First 1
    $flUrl = "$($flJson.base_url)/$($rel.archive)"
    Download-And-Extract -Name "Flutter" -Url $flUrl -ZipPath (Join-Path $dl "flutter.zip") -ExtractDir $tools
}

# 3. Temurin JDK 17 (portable, for Android Gradle compatibility)
if (-not (Test-Path (Join-Path $tools "jdk17\bin\java.exe"))) {
    $jdk = Invoke-RestMethod "https://api.adoptium.net/v3/assets/latest/17/hotspot?architecture=x64&image_type=jdk&os=windows&vendor=eclipse" -TimeoutSec 20
    $jdkZip = $jdk | Where-Object { $_.binary.package.name -like "*.zip" } | Select-Object -First 1
    $jdkTmp = Join-Path $tools "jdk17_tmp"
    if (Test-Path $jdkTmp) { Remove-Item -Recurse -Force $jdkTmp }
    Download-And-Extract -Name "JDK17" -Url $jdkZip.binary.package.link -ZipPath (Join-Path $dl "jdk17.zip") -ExtractDir $jdkTmp
    $inner = Get-ChildItem $jdkTmp -Directory | Select-Object -First 1
    Move-Item $inner.FullName (Join-Path $tools "jdk17")
    Remove-Item -Recurse -Force $jdkTmp
}

# 4. Android Command-line Tools (latest revision from repository2-3.xml)
$cmdlineLatest = Join-Path $tools "android-sdk\cmdline-tools\latest"
if (-not (Test-Path (Join-Path $cmdlineLatest "bin\sdkmanager.bat"))) {
    $xmlText = (Invoke-WebRequest "https://dl.google.com/android/repository/repository2-3.xml" -UseBasicParsing -TimeoutSec 25).Content
    $matches = [regex]::Matches($xmlText, 'commandlinetools-win-(\d+)_latest\.zip')
    $best = $matches | Sort-Object { [int64]$_.Groups[1].Value } -Descending | Select-Object -First 1
    $andUrl = "https://dl.google.com/android/repository/$($best.Value)"
    $andTmp = Join-Path $tools "android_tmp"
    if (Test-Path $andTmp) { Remove-Item -Recurse -Force $andTmp }
    Download-And-Extract -Name "AndroidCmdTools" -Url $andUrl -ZipPath (Join-Path $dl "cmdline-tools.zip") -ExtractDir $andTmp
    New-Item -ItemType Directory -Force -Path (Join-Path $tools "android-sdk\cmdline-tools") | Out-Null
    Move-Item (Join-Path $andTmp "cmdline-tools") $cmdlineLatest
    Remove-Item -Recurse -Force $andTmp
}

# Clean up downloaded archives to save workspace space
Remove-Item -Recurse -Force $dl -ErrorAction SilentlyContinue

# Load env and verify versions
. (Join-Path $PSScriptRoot "env.ps1")
Write-Host "=== Toolchain Verification ==="
go version
java -version
flutter --version --suppress-analytics
Write-Host "=== Installing Android SDK packages (platform-tools, android-35/36, build-tools, NDK 28.2) ==="
$androidCli = Join-Path $cmdlineLatest "bin\android.exe"
if (Test-Path $androidCli) {
    & $androidCli sdk install "platform-tools" "platforms;android-35" "platforms;android-36" "build-tools;35.0.0" "build-tools;36.0.0" "ndk;28.2.13676358"
} else {
    $sdkMgr = Join-Path $cmdlineLatest "bin\sdkmanager.bat"
    $yesInput = ("y`n" * 30)
    $yesInput | & $sdkMgr --sdk_root=$env:ANDROID_HOME --licenses | Out-Null
    & $sdkMgr --sdk_root=$env:ANDROID_HOME "platform-tools" "platforms;android-35" "platforms;android-36" "build-tools;35.0.0" "build-tools;36.0.0" "ndk;28.2.13676358"
}
Write-Host "=== ALL TOOLS READY IN .tools ==="
