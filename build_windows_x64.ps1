param(
    [string]$Proxy = "",
    [switch]$InstallMissingTools,
    [switch]$AlsoZip,
    [switch]$PortableOnly
)

$ErrorActionPreference = "Stop"

# 1. Proxy settings (only apply if explicitly provided or 127.0.0.1:7890 is reachable)
if (-not $Proxy) {
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $ar = $tcp.BeginConnect("127.0.0.1", 7890, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne(200, $false) -and $tcp.Connected) {
            $Proxy = "http://127.0.0.1:7890"
        }
        $tcp.Close()
    } catch {
        # No local proxy on 7890; use direct connection
    }
}

if ($Proxy) {
    Write-Host "Using proxy: $Proxy" -ForegroundColor DarkGray
    $env:HTTP_PROXY = $Proxy
    $env:HTTPS_PROXY = $Proxy
    $env:CARGO_HTTP_PROXY = $Proxy
    # Avoid ALL_PROXY (socks5h) issues in Cargo
    Remove-Item Env:ALL_PROXY -ErrorAction SilentlyContinue
    Remove-Item Env:all_proxy -ErrorAction SilentlyContinue
}

# 2. D-drive toolchains and caches
$cacheRoot = Join-Path $PSScriptRoot "build\.cache"
$env:GOPATH = Join-Path $cacheRoot "gopath"
$env:GOMODCACHE = Join-Path $cacheRoot "gomod"
$env:GOCACHE = Join-Path $cacheRoot "gocache"
$env:GOPROXY = "https://goproxy.cn,https://proxy.golang.org,direct"
$env:GOFLAGS = "-buildvcs=false"

$env:RUSTUP_HOME = "D:\Rust\rustup"
$env:CARGO_HOME = "D:\Rust\cargo"
$env:CARGO_INCREMENTAL = "0"

$goBin = if (Test-Path "D:\Go1.27.3\bin\go.exe") { "D:\Go1.27.3\bin" } else { "D:\Go\bin" }
if (Test-Path "D:\Go1.27.3\bin\go.exe") {
    $env:GO = "D:\Go1.27.3\bin\go.exe"
}
if (-not $env:LIBCLANG_PATH) {
    foreach ($dir in @("D:\LLVM\LLVM\bin", "D:\LLVM\bin", "C:\Program Files\LLVM\bin")) {
        if (Test-Path (Join-Path $dir "libclang.dll")) {
            $env:LIBCLANG_PATH = $dir
            break
        }
    }
}
$env:PATH = @(
    "D:\flutter\bin",
    $goBin,
    "D:\Rust\cargo\bin",
    $env:PATH,
    "D:\mingw64\mingw64\bin"
) -join ";"

# 3. Verify Visual Studio C++ + CMake toolchain required by Flutter Windows
$vswhere = "C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe"
$vsSetup = "C:\Program Files (x86)\Microsoft Visual Studio\Installer\setup.exe"
$vsWithCmake = $null
if (Test-Path $vswhere) {
    $vsWithCmake = & $vswhere -all -products * `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
        -requires Microsoft.VisualStudio.Component.VC.CMake.Project `
        -property installationPath | Select-Object -First 1
}

if (-not $vsWithCmake) {
    $vsBase = $null
    if (Test-Path $vswhere) {
        $vsBase = & $vswhere -all -products * -property installationPath | Select-Object -First 1
    }
    if ($InstallMissingTools -and $vsBase -and (Test-Path $vsSetup)) {
        Write-Host "Installing missing Visual Studio component: Microsoft.VisualStudio.Component.VC.CMake.Project ..." -ForegroundColor Yellow
        $args = @(
            "modify",
            "--installPath", "`"$vsBase`"",
            "--add", "Microsoft.VisualStudio.Component.VC.CMake.Project",
            "--passive",
            "--norestart"
        )
        $proc = Start-Process -FilePath $vsSetup -ArgumentList $args -Verb RunAs -Wait -PassThru
        if ($proc.ExitCode -ne 0 -and $proc.ExitCode -ne 3010) {
            throw "Visual Studio Installer exited with code $($proc.ExitCode)"
        }
        $vsWithCmake = & $vswhere -all -products * `
            -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
            -requires Microsoft.VisualStudio.Component.VC.CMake.Project `
            -property installationPath | Select-Object -First 1
    }
}

if (-not $vsWithCmake) {
    $installHint = if (Test-Path $vsSetup) {
        "  & `"$vsSetup`" modify --installPath `"D:\VSBuildTools`" --add Microsoft.VisualStudio.Component.VC.CMake.Project --passive --norestart"
    } else {
        "  Open Visual Studio Installer and add 'C++ CMake tools for Windows' (Microsoft.VisualStudio.Component.VC.CMake.Project)."
    }
    Write-Host ""
    Write-Host "Visual Studio is missing the 'C++ CMake tools for Windows' component." -ForegroundColor Red
    Write-Host "Run this script with -InstallMissingTools (triggers UAC), or run in an Administrator PowerShell:" -ForegroundColor Yellow
    Write-Host $installHint -ForegroundColor Cyan
    Write-Host ""
    exit 1
}

Write-Host "Using Visual Studio toolchain: $vsWithCmake" -ForegroundColor Green

# 4. Select the highest COMPLETE Windows 10/11 SDK so CMake never picks a partial SDK folder (e.g. 10.0.28000.0 without UCRT/UAP.props)
function Find-CompleteWindowsSdk {
    $kitsRoot = "C:\Program Files (x86)\Windows Kits\10"
    if (-not (Test-Path (Join-Path $kitsRoot "Include"))) { return $null }
    $candidates = Get-ChildItem (Join-Path $kitsRoot "Include") -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
        Sort-Object { [version]$_.Name } -Descending
    foreach ($dir in $candidates) {
        $ver = $dir.Name
        $hasUap = Test-Path (Join-Path $kitsRoot "DesignTime\CommonConfiguration\Neutral\UAP\$ver\UAP.props")
        $hasShared = Test-Path (Join-Path $kitsRoot "Include\$ver\shared\sdkddkver.h")
        $hasUcrt = Test-Path (Join-Path $kitsRoot "Include\$ver\ucrt\stdio.h")
        $hasLib = Test-Path (Join-Path $kitsRoot "Lib\$ver\um\x64\gdi32.lib")
        if ($hasUap -and $hasShared -and $hasUcrt -and $hasLib) {
            return $ver
        }
    }
    return $null
}

# 5. Locate or install Inno Setup 6 (ISCC.exe) for building the .exe installer
function Find-Iscc {
    $dirs = @(
        $env:INNO_SETUP_PATH,
        "D:\InnoSetup6",
        "D:\Inno Setup 6",
        "C:\Program Files (x86)\Inno Setup 6",
        "C:\Program Files\Inno Setup 6",
        (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 6")
    )
    foreach ($dir in $dirs) {
        if ($dir) {
            $exe = Join-Path $dir "ISCC.exe"
            if (Test-Path $exe) { return $exe }
        }
    }
    $cmd = Get-Command iscc -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

$iscc = $null
if (-not $PortableOnly) {
    $iscc = Find-Iscc
    if (-not $iscc) {
        Write-Host "Inno Setup 6 (ISCC.exe) not found. Installing via winget to D:\InnoSetup6..." -ForegroundColor Yellow
        winget install --exact --id JRSoftware.InnoSetup --scope user --location "D:\InnoSetup6" --accept-source-agreements --accept-package-agreements
        $iscc = Find-Iscc
    }
    if (-not $iscc) {
        throw "Failed to locate ISCC.exe (Inno Setup 6). Please install Inno Setup 6 or set INNO_SETUP_PATH and re-run."
    }
    Write-Host "Using Inno Setup compiler: $iscc" -ForegroundColor Green
}

# 6. Build Windows x64 Release and package .exe installer
Push-Location $PSScriptRoot
try {
    $buildTmp = Join-Path $PSScriptRoot "build\tmp"
    New-Item -ItemType Directory -Force -Path $buildTmp | Out-Null
    $env:TEMP = $buildTmp
    $env:TMP = $buildTmp

    # Pin CMake to the highest complete Windows SDK
    $winSdk = Find-CompleteWindowsSdk
    if ($winSdk) {
        Write-Host "Using complete Windows SDK: $winSdk" -ForegroundColor Green
        $tcFile = Join-Path $buildTmp "win_sdk_toolchain.cmake"
        @(
            "set(CMAKE_SYSTEM_VERSION `"$winSdk`" CACHE STRING `"`" FORCE)"
            "set(CMAKE_VS_WINDOWS_TARGET_PLATFORM_VERSION `"$winSdk`" CACHE STRING `"`" FORCE)"
            "set(CMAKE_VS_WINDOWS_TARGET_PLATFORM_VERSION_MAXIMUM `"$winSdk`" CACHE STRING `"`" FORCE)"
        ) | Set-Content -Path $tcFile -Encoding Ascii
        $env:CMAKE_TOOLCHAIN_FILE = $tcFile

        # Clear stale CMake build dir if a previous failed configure cached a broken SDK version
        $winBuildDir = Join-Path $PSScriptRoot "build\windows\x64"
        $cmakeCache = Join-Path $winBuildDir "CMakeCache.txt"
        if (Test-Path $winBuildDir) {
            $cacheText = if (Test-Path $cmakeCache) { Get-Content -Raw $cmakeCache -ErrorAction SilentlyContinue } else { "" }
            if (-not $cacheText -or ($cacheText -notmatch [regex]::Escape($winSdk))) {
                Write-Host "Clearing stale CMake cache in build\windows\x64..." -ForegroundColor Yellow
                Remove-Item -Recurse -Force $winBuildDir -ErrorAction SilentlyContinue
            }
        }
    }

    # Ensure build_assets is enabled so Core, Helper, and rust_api are built
    $pubspecText = Get-Content -Raw (Join-Path $PSScriptRoot "pubspec.yaml")
    if ($pubspecText -match 'build_assets:\s*false') {
        throw "pubspec.yaml has build_assets: false. Restore it to true before building a release."
    }

    Write-Host "Building FlClashX Windows x64 release..." -ForegroundColor Cyan
    flutter build windows --release --dart-define=APP_ENV=stable
    if ($LASTEXITCODE -ne 0) {
        throw "flutter build windows failed with exit code $LASTEXITCODE"
    }

    $releaseDir = Join-Path $PSScriptRoot "build\windows\x64\runner\Release"
    $requiredFiles = @(
        "FlClashX.exe",
        "FlClashXCore.exe",
        "FlClashXHelperService.exe",
        "manifest.json",
        "EnableLoopback.exe"
    )
    $missing = $requiredFiles | Where-Object { -not (Test-Path (Join-Path $releaseDir $_)) }
    if ($missing) {
        throw "Build output is missing expected files in ${releaseDir}: $($missing -join ', ')"
    }

    # Parse version from pubspec.yaml
    $version = "0.9.6"
    if ($pubspecText -match '(?m)^version:\s*([^\s+]+)') {
        $version = $Matches[1]
    }

    $distDir = Join-Path $PSScriptRoot "dist"
    New-Item -ItemType Directory -Force -Path $distDir | Out-Null

    if (-not $PortableOnly) {
        # Parse windows/packaging/exe/make_config.yaml
        $makeConfig = @{}
        foreach ($line in (Get-Content -Encoding UTF8 (Join-Path $PSScriptRoot "windows\packaging\exe\make_config.yaml"))) {
            if ($line -match '^\s*([a-zA-Z0-9_]+)\s*:\s*(.+?)\s*$') {
                $makeConfig[$Matches[1]] = $Matches[2].Trim('"', "'")
            }
        }

        $baseName = "FlClashX-$version-windows-amd64-setup"
        $issPath = Join-Path $distDir "$baseName.iss"
        $templatePath = Join-Path $PSScriptRoot "windows\packaging\exe\$($makeConfig['script_template'])"
        $template = [System.IO.File]::ReadAllText($templatePath, [System.Text.Encoding]::UTF8)

        $appName = $makeConfig['app_name']
        $vars = @{
            "APP_ID"                      = $makeConfig['app_id']
            "APP_NAME"                    = $appName
            "APP_VERSION"                 = $version
            "DISPLAY_NAME"                = $makeConfig['display_name']
            "PUBLISHER_NAME"              = $makeConfig['publisher']
            "PUBLISHER_URL"               = $makeConfig['publisher_url']
            "INSTALL_DIR_NAME"            = "{autopf64}\$appName"
            "EXECUTABLE_NAME"             = $makeConfig['executable_name']
            "OUTPUT_BASE_FILENAME"        = $baseName
            "SOURCE_DIR"                  = $releaseDir
            "SETUP_ICON_FILE"             = (Join-Path $PSScriptRoot $makeConfig['setup_icon_file'])
            "CHINESE_SIMPLIFIED_MESSAGES" = (Join-Path $PSScriptRoot "windows\packaging\exe\ChineseSimplified.isl")
            "ARCH"                        = "x64"
        }

        $rendered = [regex]::Replace($template, '\{\{([A-Z_]+)\}\}', {
            param($m)
            $k = $m.Groups[1].Value
            if (-not $vars.ContainsKey($k)) {
                throw "inno_setup.iss uses unhandled placeholder {{$k}}"
            }
            return $vars[$k]
        })

        # Write UTF-8 with BOM (required by Inno Setup for ChineseSimplified.isl / Unicode)
        [System.IO.File]::WriteAllText($issPath, $rendered, [System.Text.UTF8Encoding]::new($true))

        Write-Host "Packaging Windows x64 installer (.exe) with Inno Setup..." -ForegroundColor Cyan
        & $iscc $issPath
        $isccExit = $LASTEXITCODE
        Remove-Item -Force $issPath -ErrorAction SilentlyContinue
        if ($isccExit -ne 0) {
            throw "ISCC.exe failed with exit code $isccExit"
        }

        $exePath = Join-Path $distDir "$baseName.exe"
        $exeInfo = Get-Item $exePath
        Write-Host ""
        Write-Host "Build succeeded!" -ForegroundColor Green
        Write-Host ("Installer EXE: {0} ({1:N2} MB)" -f $exeInfo.FullName, ($exeInfo.Length / 1MB)) -ForegroundColor Green
    }
    Write-Host "Release directory: $releaseDir" -ForegroundColor DarkGray

    if ($AlsoZip -or $PortableOnly) {
        $zipPath = Join-Path $distDir "FlClashX-$version-windows-amd64.zip"
        if (Test-Path $zipPath) {
            Remove-Item -Force $zipPath
        }
        Write-Host "Packaging portable ZIP: $zipPath ..." -ForegroundColor Cyan
        Compress-Archive -Path (Join-Path $releaseDir "*") -DestinationPath $zipPath -CompressionLevel Optimal
        $zipInfo = Get-Item $zipPath
        Write-Host ("Portable ZIP: {0} ({1:N2} MB)" -f $zipInfo.FullName, ($zipInfo.Length / 1MB)) -ForegroundColor Green
    }
} finally {
    Pop-Location
}
