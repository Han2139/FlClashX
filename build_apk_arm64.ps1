param(
    [string]$Proxy = "http://127.0.0.1:7890"
)

$ErrorActionPreference = "Stop"

# 1. Proxy settings
if ($Proxy) {
    $env:HTTP_PROXY = $Proxy
    $env:HTTPS_PROXY = $Proxy
    $env:ALL_PROXY = $Proxy
    $env:CARGO_HTTP_PROXY = $Proxy
}

# 2. D-drive toolchains and caches
$env:ANDROID_HOME = "D:\Android\Sdk"
$env:ANDROID_SDK_ROOT = "D:\Android\Sdk"
$env:ANDROID_NDK_HOME = "D:\Android\Sdk\ndk\28.2.13676358"
$env:GRADLE_USER_HOME = "D:\Android\.gradle"
$env:JAVA_HOME = "C:\Program Files\Microsoft\jdk-21.0.11.10-hotspot"

$cacheRoot = Join-Path $PSScriptRoot "build\.cache"
$env:GOPATH = Join-Path $cacheRoot "gopath"
$env:GOMODCACHE = Join-Path $cacheRoot "gomod"
$env:GOCACHE = Join-Path $cacheRoot "gocache"
$env:GOPROXY = "https://goproxy.cn,https://proxy.golang.org,direct"
$env:GOFLAGS = "-buildvcs=false"

$env:RUSTUP_HOME = "D:\Rust\rustup"
$env:CARGO_HOME = "D:\Rust\cargo"

$goBin = if (Test-Path "D:\Go1.27.3\bin\go.exe") { "D:\Go1.27.3\bin" } else { "D:\Go\bin" }
if (Test-Path "D:\Go1.27.3\bin\go.exe") {
    $env:GO = "D:\Go1.27.3\bin\go.exe"
}
$env:PATH = @(
    "D:\flutter\bin",
    $goBin,
    "D:\Rust\cargo\bin",
    "$env:JAVA_HOME\bin",
    "$env:ANDROID_HOME\platform-tools",
    $env:PATH,
    "D:\mingw64\mingw64\bin"
) -join ";"

# 3. Locate libclang.dll required by rquickjs bindgen for Android on Windows
function Find-LibclangDir {
    $directDirs = @(
        $env:LIBCLANG_PATH,
        "D:\LLVM\bin",
        "C:\Program Files\LLVM\bin",
        "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Tools\Llvm\x64\bin",
        "C:\Program Files\Microsoft Visual Studio\2022\BuildTools\VC\Tools\Llvm\x64\bin"
    )
    foreach ($dir in $directDirs) {
        if ($dir -and (Test-Path (Join-Path $dir "libclang.dll"))) {
            return $dir
        }
    }
    if (Test-Path "D:\LLVM") {
        $found = Get-ChildItem -Path "D:\LLVM" -Recurse -Filter "libclang.dll" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) {
            return $found.DirectoryName
        }
    }
    return $null
}

$libclangDir = Find-LibclangDir
if (-not $libclangDir) {
    $cachedMsi = Get-ChildItem -Path (Join-Path $env:TEMP "WinGet") -Recurse -Filter "LLVM-*.msi" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cachedMsi) {
        Write-Host "Found cached $($cachedMsi.Name). Extracting to D:\LLVM..." -ForegroundColor Yellow
        New-Item -ItemType Directory -Force -Path "D:\LLVM" | Out-Null
        $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList "/a `"$($cachedMsi.FullName)`" /qn TARGETDIR=`"D:\LLVM`"" -Wait -PassThru
        if ($proc.ExitCode -ne 0) {
            Write-Host "msiexec extract exited with $($proc.ExitCode), falling back to winget..." -ForegroundColor Yellow
        }
        $libclangDir = Find-LibclangDir
    }
}

if (-not $libclangDir) {
    Write-Host "libclang.dll not found. Installing LLVM to D:\LLVM via winget..." -ForegroundColor Yellow
    winget install --exact --id LLVM.LLVM --location "D:\LLVM" --accept-source-agreements --accept-package-agreements
    $libclangDir = Find-LibclangDir
}

if ($libclangDir) {
    $env:LIBCLANG_PATH = $libclangDir
    Write-Host "Using LIBCLANG_PATH=$env:LIBCLANG_PATH" -ForegroundColor Green
} else {
    throw "Failed to locate libclang.dll. Please install LLVM (e.g. to D:\LLVM) and set LIBCLANG_PATH=<llvm>\bin, then re-run this script."
}

# 4. Redirect TEMP/TMP into workspace build\tmp and build APK
Push-Location $PSScriptRoot
try {
    $buildTmp = Join-Path $PSScriptRoot "build\tmp"
    New-Item -ItemType Directory -Force -Path $buildTmp | Out-Null
    $env:TEMP = $buildTmp
    $env:TMP = $buildTmp

    # Build tiny .exe wrappers next to NDK clang.exe on Windows (concord-tsnet rejects .cmd wrappers, and cc-rs expects sibling clang.exe).
    $ndkBin = "$env:ANDROID_NDK_HOME\toolchains\llvm\prebuilt\windows-x86_64\bin"
    $gccExe = "D:\mingw64\mingw64\bin\gcc.exe"
    if ((Test-Path $gccExe) -and (Test-Path "$ndkBin\clang.exe")) {
        foreach ($pair in @(
            @("aarch64-linux-android24-clang.exe", "$ndkBin\clang.exe", "--target=aarch64-linux-android24"),
            @("aarch64-linux-android24-clang++.exe", "$ndkBin\clang++.exe", "--target=aarch64-linux-android24")
        )) {
            $outExe = Join-Path $ndkBin $pair[0]
            if (-not (Test-Path $outExe)) {
                $srcPath = Join-Path $buildTmp ($pair[0] + ".c")
                $targetExeEsc = $pair[1].Replace("\", "\\")
                $targetFlag = $pair[2]
                $cCode = @"
#include <process.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
    char **nargv = (char **)malloc((argc + 3) * sizeof(char *));
    int idx = 0;
    nargv[idx++] = "$targetExeEsc";
    if (!(argc > 1 && strcmp(argv[1], "-cc1") == 0)) {
        nargv[idx++] = "$targetFlag";
    }
    for (int i = 1; i < argc; i++) nargv[idx++] = argv[i];
    nargv[idx] = NULL;
    return (int)_spawnv(_P_WAIT, "$targetExeEsc", (const char *const *)nargv);
}
"@
                [System.IO.File]::WriteAllText($srcPath, $cCode, [System.Text.UTF8Encoding]::new($false))
                & $gccExe -O2 -o $outExe $srcPath
                if ($LASTEXITCODE -ne 0) { throw "Failed to build NDK clang wrapper $outExe" }
                Remove-Item -Force $srcPath -ErrorAction SilentlyContinue
            }
        }
    }

    Write-Host "Building FlClashX Android arm64-v8a release APK..." -ForegroundColor Cyan
    # Match official Flutter 3.50.1 stable CI (local SDK on detached tag defaults to master, which turns on HCPP/SurfaceControl).
    $env:FLUTTER_ENABLE_HCPP = "false"
    flutter build apk --release --dart-define=APP_ENV=stable --target-platform android-arm64 --split-per-abi
    if ($LASTEXITCODE -ne 0) {
        throw "flutter build apk failed with exit code $LASTEXITCODE"
    }

    $apk = Join-Path $PSScriptRoot "build\app\outputs\flutter-apk\app-arm64-v8a-release.apk"
    if (Test-Path $apk) {
        $info = Get-Item $apk
        Write-Host ""
        Write-Host "Build succeeded!" -ForegroundColor Green
        Write-Host ("APK: {0} ({1:N2} MB)" -f $info.FullName, ($info.Length / 1MB)) -ForegroundColor Green
    }
} finally {
    Pop-Location
}
