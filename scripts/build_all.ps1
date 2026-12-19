$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot "env.ps1")

Write-Host "=== [1/4] Building Go astracast-core.exe ==="
Push-Location (Join-Path $root "server")
New-Item -ItemType Directory -Force -Path bin | Out-Null
go test -v ./...
if ($LASTEXITCODE -ne 0) { throw "Go tests failed" }
go build -ldflags="-s -w" -o bin\astracast-core.exe .\cmd\astracast-core
if ($LASTEXITCODE -ne 0) { throw "Go build failed" }
Pop-Location

Write-Host "=== [2/4] Building Windows C++20 DXGI+NVENC Capture Engine ==="
$vcvars = "C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
$cmake = "C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
$ninja = "C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
$cppCmd = "call `"$vcvars`" && `"$cmake`" -S `"$root\native\windows_capture`" -B `"$root\native\windows_capture\build`" -G Ninja -DCMAKE_MAKE_PROGRAM=`"$ninja`" -DCMAKE_BUILD_TYPE=Release && `"$cmake`" --build `"$root\native\windows_capture\build`""
& cmd.exe /c $cppCmd
if ($LASTEXITCODE -ne 0) { throw "C++ capture build failed" }

Write-Host "=== [3/4] Building Flutter Windows Release ==="
Push-Location (Join-Path $root "app")
flutter test
if ($LASTEXITCODE -ne 0) { throw "Flutter tests failed" }
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "Flutter Windows build failed" }

Write-Host "=== [4/4] Building Flutter Android Release APK ==="
flutter build apk --release
if ($LASTEXITCODE -ne 0) { throw "Flutter Android APK build failed" }
Pop-Location

Write-Host "=== ALL BUILDS SUCCEEDED ==="
Write-Host "Windows Bundle : $root\app\build\windows\x64\runner\Release\astracast.exe"
Write-Host "Android APK    : $root\app\build\app\outputs\flutter-apk\app-release.apk"
