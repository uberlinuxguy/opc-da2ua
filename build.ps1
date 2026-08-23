# Build script for OPC DA→UA Gateway (32-bit Python 3.12)
# Uses Python 3.12-32 + PyQt5 (Qt 5.15) + asyncua 2.x + OpenOPC-DA
# Creates a single-file Windows executable using Nuitka (--onefile)

$ErrorActionPreference = "Stop"

# Check for arguments
$Clean = $args -contains "clean"
$VenvOnly = $args -contains "venv"

Write-Host "========================================" -ForegroundColor Cyan
if ($VenvOnly) {
    Write-Host "  OPC DA-to-UA Gateway (Venv Setup Only)" -ForegroundColor Cyan
} else {
    Write-Host "  OPC DA-to-UA Gateway Build" -ForegroundColor Cyan
}
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

$VENV_DIR = "venv"
$PYTHON_EXE = "$VENV_DIR\Scripts\python.exe"
$NUITKA_VERSION = "2.7.0"  # Nuitka for Python 3.12 support

# ------------------------------------------------------------------
# Step 1: Install Python 3.12-32 if not present
# ------------------------------------------------------------------
Write-Host "[1/4] Checking for 32-bit Python 3.12..." -ForegroundColor Yellow

# Only look for 32-bit Python 3.12 (required for OPC DA COM + asyncua 2.x)
$python312_paths = @(
    "$env:LOCALAPPDATA\Programs\Python\Python312-32\python.exe",
    "C:\Python312-32\python.exe",
    "C:\Program Files (x86)\Python312-32\python.exe"
)

# CI (or any environment that installs Python to a non-standard location) can
# point directly at the interpreter via PYTHON312_32_EXE instead of relying
# on the hardcoded install paths above.
$python312_exe = $null
if ($env:PYTHON312_32_EXE -and (Test-Path $env:PYTHON312_32_EXE)) {
    $python312_exe = $env:PYTHON312_32_EXE
} else {
    foreach ($p in $python312_paths) {
        if (Test-Path $p) {
            $python312_exe = $p
            break
        }
    }
}

if (-not $python312_exe) {
    Write-Host ""
    Write-Host "ERROR: 32-bit Python 3.12 not found on this system." -ForegroundColor Red
    Write-Host ""
    Write-Host "Please install 32-bit Python 3.12 from:" -ForegroundColor Yellow
    Write-Host "  https://www.python.org/ftp/python/3.12.10/python-3.12.10.exe" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "IMPORTANT: Select 'Install for all users' and check" -ForegroundColor Yellow
    Write-Host "'Add Python 3.12 to PATH' during installation." -ForegroundColor Yellow
    Write-Host "Make sure to select the 32-bit (x86) installer." -ForegroundColor Yellow
    Write-Host ""
    exit 1
}

Write-Host "  Found: $python312_exe" -ForegroundColor Green

# ------------------------------------------------------------------
# Step 2: Create virtual environment
# ------------------------------------------------------------------
Write-Host ""
Write-Host "[2/4] Setting up virtual environment..." -ForegroundColor Yellow

if ($Clean) {
    Write-Host "  Removing existing venv..." -ForegroundColor Gray
    Remove-Item -Recurse -Force $VENV_DIR -ErrorAction SilentlyContinue
    $clean_dirs = @("dist", "build", "opc_da2ua.build", "opc_da2ua.dist", "opc_da2ua.onefile-build")
    foreach ($dir in $clean_dirs) {
        if (Test-Path $dir) {
            Write-Host "  Removing $dir..." -ForegroundColor Gray
            Remove-Item -Recurse -Force $dir
        }
    }
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "  Clean complete!" -ForegroundColor Green
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    exit 0
}

if (Test-Path $VENV_DIR) {
    Write-Host "  Reusing existing venv" -ForegroundColor Gray
} else {
    & $python312_exe -m venv $VENV_DIR
    Write-Host "  Created: $VENV_DIR" -ForegroundColor Green
}

# ------------------------------------------------------------------
# Step 3: Install dependencies
# ------------------------------------------------------------------
Write-Host ""
Write-Host "[3/4] Installing dependencies (this may take a few minutes)..." -ForegroundColor Yellow

# Upgrade pip first
& $PYTHON_EXE -m pip install --upgrade pip setuptools wheel --quiet

# Install psutil from binary wheel (avoids building from source)
& $PYTHON_EXE -m pip install psutil --only-binary :all: --quiet

# Install requirements
& $PYTHON_EXE -m pip install -r requirements.txt --quiet

# Install Nuitka
Write-Host "  Installing Nuitka $NUITKA_VERSION..." -ForegroundColor Gray
& $PYTHON_EXE -m pip install "nuitka==$NUITKA_VERSION" --quiet

Write-Host "  Dependencies installed." -ForegroundColor Green

# If "venv" argument was passed, stop here
if ($VenvOnly) {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "  Virtual environment ready!" -ForegroundColor Green
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "To activate the venv:" -ForegroundColor Yellow
    Write-Host "  .\$VENV_DIR\Scripts\Activate.ps1" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "To run the application:" -ForegroundColor Yellow
    Write-Host "  .\$VENV_DIR\Scripts\python.exe opc_da2ua.py" -ForegroundColor Cyan
    Write-Host ""
    exit 0
}

# ------------------------------------------------------------------
# Step 4: Build with Nuitka
# ------------------------------------------------------------------
Write-Host ""
Write-Host "[4/4] Building with Nuitka..." -ForegroundColor Yellow
Write-Host ""

# asyncua's whole tree is shipped as plain (uncompiled) source rather than
# compiled by Nuitka. Two of its files (object_ids.py, uaprotocol_auto.py)
# are huge auto-generated modules that make Nuitka's own optimizer run out
# of memory, and mixing a compiled asyncua package with a few excluded
# submodules breaks imports in onefile mode (the compiled parent package's
# synthetic __path__ can't locate real sibling source files after onefile
# extraction). Shipping the whole package as data sidesteps both problems:
# nothing under asyncua is ever compiled, so it loads via normal filesystem
# imports end to end. --include-data-dir only copies non-code files, so
# every .py file needs its own explicit --include-data-files entry.
$asyncuaSrcDir = "venv/Lib/site-packages/asyncua"
$asyncuaDataFileArgs = Get-ChildItem -Path $asyncuaSrcDir -Recurse -Filter "*.py" | ForEach-Object {
    $relPath = $_.FullName.Substring((Resolve-Path $asyncuaSrcDir).Path.Length + 1) -replace '\\', '/'
    "--include-data-files=$asyncuaSrcDir/${relPath}=asyncua/$relPath"
}

# asyncua/__init__.py reads its own version via importlib.metadata, which
# needs the package's *.dist-info directory alongside it - not just the
# source tree - or it raises PackageNotFoundError at import time.
$asyncuaDistInfo = Get-ChildItem -Path "venv/Lib/site-packages" -Directory -Filter "asyncua-*.dist-info" | Select-Object -First 1

$nuitkaArgs = @(
    "--onefile"
    "--assume-yes-for-downloads"
    "--output-dir=dist"
    "--output-filename=opc_da2ua.exe"
    "--include-package=PyQt5"
    "--nofollow-import-to=asyncua"
    "--include-data-dir=$asyncuaSrcDir=asyncua"
    "--include-data-dir=venv/Lib/site-packages/$($asyncuaDistInfo.Name)=$($asyncuaDistInfo.Name)"
) + $asyncuaDataFileArgs + @(
    # asyncua's own runtime dependencies (per its METADATA Requires-Dist).
    # Since asyncua itself is excluded from compilation, Nuitka's static
    # import analysis never sees these imports, so they must be listed
    # explicitly or they silently go missing from the onefile bundle.
    "--include-package=aiosqlite"
    "--include-package=anyio"
    "--include-package=dateutil"
    "--include-package=pytz"
    "--include-package=sortedcontainers"
    "--include-package=OpenSSL"
    "--include-module=typing_extensions"
    # Standard library modules asyncua's source imports directly. Nuitka
    # only bundles stdlib modules it can see referenced from compiled
    # code, so these are invisible to it the same way the third-party
    # dependencies above are, and go missing one at a time otherwise
    # (found by scanning every top-level import across the asyncua
    # source tree, minus wait_for2 and IPython which are guarded behind
    # a Python-version check and a try/except respectively).
    # (binascii, itertools, math are C builtins baked into the interpreter
    # itself - no file on disk, so they're always available and must NOT
    # be passed to --include-module: Nuitka's own locateModule() returns
    # a None filename for them, which crashes scanPluginSinglePath().)
    "--include-module=abc"
    "--include-module=argparse"
    "--include-module=base64"
    "--include-module=code"
    "--include-package=collections"
    "--include-package=concurrent"
    "--include-module=contextvars"
    "--include-module=copy"
    "--include-module=dataclasses"
    "--include-module=enum"
    "--include-module=functools"
    "--include-module=hashlib"
    "--include-module=inspect"
    "--include-module=io"
    "--include-module=keyword"
    "--include-module=pathlib"
    "--include-module=pickle"
    "--include-package=re"
    "--include-module=socket"
    "--include-module=types"
    "--include-module=typing"
    "--include-package=urllib"
    "--include-module=uuid"
    "--include-module=shelve"
    "--include-package=sqlite3"
    "--include-module=struct"
    "--include-package=xml"
    "--include-package=OpenOPC"
    "--include-package=cryptography"
    "--include-package=win32com"
    "--include-module=pythoncom"
    "--include-module=pywintypes"
    "--include-module=win32api"
    "--include-module=win32con"
    "--enable-plugin=pyqt5"
    "--show-scons"
    "opc_da2ua.py"
)

# Nuitka writes normal progress/info messages to stderr. If this script's
# output is piped or redirected (logging, CI, etc.), PowerShell wraps those
# stderr lines as ErrorRecords, and $ErrorActionPreference = "Stop" would
# then abort the build on the very first one. Relax it for just this call
# and rely on the actual process exit code instead.
$prevErrorActionPreference = $ErrorActionPreference
$ErrorActionPreference = "Continue"

& $PYTHON_EXE -m nuitka @nuitkaArgs
$nuitka_exit_code = $LASTEXITCODE
$ErrorActionPreference = $prevErrorActionPreference

if ($nuitka_exit_code -ne 0) {
    Write-Host ""
    Write-Host "  Nuitka exited with code $nuitka_exit_code" -ForegroundColor Red
}

# ------------------------------------------------------------------
# Results
# ------------------------------------------------------------------
Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan

$exe_path = "dist\opc_da2ua.exe"
if (Test-Path $exe_path) {
    Write-Host "  BUILD SUCCESSFUL!" -ForegroundColor Green
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Output: $exe_path" -ForegroundColor Cyan

    $size = [math]::Round((Get-Item $exe_path).Length / 1MB, 2)
    Write-Host "Size: ${size} MB" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "This executable is compatible with:" -ForegroundColor Green
    Write-Host "  - Windows Server 2012 R2" -ForegroundColor White
    Write-Host "  - Windows 8.1" -ForegroundColor White
    Write-Host "  - Windows 10 / 11" -ForegroundColor White
    Write-Host "  - Windows Server 2016 / 2019 / 2022" -ForegroundColor White
    Write-Host ""
    Write-Host "To deploy, copy just 'opc_da2ua.exe' to the target machine" -ForegroundColor Cyan
    Write-Host "and run it. On first launch it unpacks to a temp folder," -ForegroundColor Cyan
    Write-Host "so allow a few extra seconds of startup time." -ForegroundColor Cyan
} else {
    Write-Host "  BUILD FAILED!" -ForegroundColor Red
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Check the output above for errors." -ForegroundColor Yellow
}