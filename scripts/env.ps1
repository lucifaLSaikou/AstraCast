# Source this script in PowerShell: . .\scripts\env.ps1
# Configures all workspace-local portable toolchains (Go, Flutter, JDK 17, Android SDK, VS CMake/Ninja)

$script:WorkspaceRoot = Split-Path -Parent $PSScriptRoot
$script:ToolsDir = Join-Path $script:WorkspaceRoot ".tools"

$env:ASTRA_TOOLS_DIR = $script:ToolsDir
$env:GOROOT = Join-Path $script:ToolsDir "go"
$env:GOPATH = Join-Path $script:ToolsDir "cache\gopath"
$env:GOCACHE = Join-Path $script:ToolsDir "cache\gocache"
$env:GOMODCACHE = Join-Path $script:ToolsDir "cache\gomodcache"

$env:FLUTTER_ROOT = Join-Path $script:ToolsDir "flutter"
$env:PUB_CACHE = Join-Path $script:ToolsDir "cache\pub"

$env:JAVA_HOME = Join-Path $script:ToolsDir "jdk17"
$env:ANDROID_HOME = Join-Path $script:ToolsDir "android-sdk"
$env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
$env:ANDROID_USER_HOME = Join-Path $script:ToolsDir "cache\android-home"
$env:GRADLE_USER_HOME = Join-Path $script:ToolsDir "cache\gradle"

$vsCMake = "C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin"
$vsNinja = "C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja"

$pathEntries = @(
    (Join-Path $env:GOROOT "bin"),
    (Join-Path $env:GOPATH "bin"),
    (Join-Path $env:FLUTTER_ROOT "bin"),
    (Join-Path $env:JAVA_HOME "bin"),
    (Join-Path $script:ToolsDir "gh\bin"),
    (Join-Path $env:ANDROID_HOME "cmdline-tools\latest\bin"),
    (Join-Path $env:ANDROID_HOME "platform-tools"),
    $vsCMake,
    $vsNinja
)

$existingEntries = $pathEntries | Where-Object { Test-Path $_ }
$env:PATH = ($existingEntries -join ";") + ";" + $env:PATH
