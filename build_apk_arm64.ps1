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

$env:PATH = @(
    "D:\flutter\bin",
    "D:\Go\bin",
    "D:\Rust\cargo\bin",
    "$env:JAVA_HOME\bin",
    "$env:ANDROID_HOME\platform-tools",
    $env:PATH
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
