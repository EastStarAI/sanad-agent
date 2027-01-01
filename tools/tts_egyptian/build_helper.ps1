# SPDX-License-Identifier: GPL-3.0-only
#
# Builds the Egyptian voice helper (`eghelper.exe`) for windows-x64, writes
# `eghelper-<version>-windows-x64.tar.gz` and runs the checker on it.
# Every download is pinned in pins.txt by SHA-256 and by the commit/release
# its URL names. Nothing is installed outside the working directory.
#
#   pwsh tools/tts_egyptian/build_helper.ps1 [-Target windows-x64] `
#       [-Work <build dir>] [-Out <output dir>]
#
# macOS and Linux use build_helper.sh. The build host must be windows-x64.

[CmdletBinding()]
param(
  [ValidateSet('windows-x64')]
  [string]$Target = 'windows-x64',
  [string]$Work = '',
  [string]$Out = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$start = Get-Date

$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$PinsPath = Join-Path $Here 'pins.txt'
$Version = '1.0.0'
if (-not $Work) { $Work = Join-Path $Here "build\$Target" }
if (-not $Out) { $Out = Join-Path $Here 'dist' }

if ($env:OS -ne 'Windows_NT') { throw 'build_helper.ps1 builds windows-x64 only; use build_helper.sh on macOS and Linux' }
if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw "windows-x64 needs an x64 host, found $env:PROCESSOR_ARCHITECTURE" }
if (-not (Test-Path $PinsPath)) { throw "missing pins.txt beside the build script" }

$Wheels = @(
  'onnxruntime-1.32.0-cp313-cp313-win_amd64.whl'
  'numpy-2.6.0-cp313-cp313-win_amd64.whl'
  'pyinstaller-6.16.0-py3-none-win_amd64.whl'
  'pefile-2024.8.26-py3-none-any.whl'
  'pywin32_ctypes-0.2.3-py3-none-any.whl'
  'pyinstaller_hooks_contrib-2026.11-py3-none-any.whl'
  'altgraph-0.17.5-py2.py3-none-any.whl'
  'packaging-26.4-py3-none-any.whl'
  'setuptools-84.2.1-py3-none-any.whl'
)
$Dl = Join-Path $Work 'dl'
New-Item -ItemType Directory -Force -Path $Work, $Dl, $Out | Out-Null

$Pins = @{}
foreach ($line in Get-Content -Path $PinsPath -Encoding UTF8) {
  if ($line -match '^\s*#' -or [string]::IsNullOrWhiteSpace($line)) { continue }
  $parts = $line -split "`t"
  if ($parts.Count -lt 3) { continue }
  if ($parts[0] -notmatch '^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$' -or ($parts[0] -split '/') -contains '.' -or ($parts[0] -split '/') -contains '..') { throw "unsafe pin key: $($parts[0])" }
  $Pins[$parts[0]] = @{ Sha256 = $parts[1]; Url = $parts[2] }
}

function Get-FileSha256([string]$Path) {
  (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Invoke-Exe {
  param([string]$Exe, [string[]]$Arguments, [string]$LogFile = '')
  if ($LogFile) {
    & $Exe @Arguments *> $LogFile
  } else {
    & $Exe @Arguments
  }
  if ($LASTEXITCODE -ne 0) {
    if ($LogFile -and (Test-Path $LogFile)) {
      $errorLines = Select-String -Path $LogFile -Pattern 'error' -CaseSensitive:$false
      if ($errorLines) { $errorLines | ForEach-Object { $_.Line } | Write-Host }
      Get-Content $LogFile -Tail 20 | Write-Host
    }
    throw "$Exe exited with $LASTEXITCODE"
  }
}

# fetch <key> <destination>: download once into $Dl\<key>, verify the pinned
# SHA-256, then copy to the destination.
function Get-PinnedFile([string]$Key, [string]$Dest) {
  if (-not $Pins.ContainsKey($Key)) { throw "no pin for $Key" }
  $pin = $Pins[$Key]
  $cached = Join-Path $Dl ($Key -replace '/', '\')
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $cached) | Out-Null
  $ok = (Test-Path $cached) -and ((Get-FileSha256 $cached) -eq $pin.Sha256)
  if (-not $ok) {
    Write-Host "fetch $Key"
    Invoke-WebRequest -Uri $pin.Url -OutFile "$cached.part" -MaximumRetryCount 3 -RetryIntervalSec 2
    Move-Item -Force "$cached.part" $cached
  }
  $got = Get-FileSha256 $cached
  if ($got -ne $pin.Sha256) { throw "sha256 mismatch for $Key`: $got" }
  if ($cached -ne $Dest) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Dest) | Out-Null
    Copy-Item -Force $cached $Dest
  }
}

foreach ($tool in @('tar', 'cmake', 'git')) {
  if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "missing required tool: $tool" }
}

# The CMake generator must name an installed Visual Studio; 17 2022 stays the
# first choice so a host that has it (the CI runner) builds exactly as before.
function Get-VsGenerator {
  $names = @{ '17' = 'Visual Studio 17 2022'; '18' = 'Visual Studio 18 2026' }
  $pf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
  $vswhere = if ($pf86) { Join-Path $pf86 'Microsoft Visual Studio\Installer\vswhere.exe' } else { '' }
  if ($vswhere -and (Test-Path -LiteralPath $vswhere)) {
    $majors = @(& $vswhere -all -products * -property installationVersion | ForEach-Object { ($_ -split '\.')[0] })
    foreach ($major in @('17', '18')) {
      if ($majors -contains $major) { return $names[$major] }
    }
  }
  return $names['17']
}
$Generator = Get-VsGenerator

Write-Host "target $Target (work $Work)"
$staleNames = @('src', 'venv', 'espeak-build', 'stage', 'cache', 'dist', 'pyi')
$marker = Join-Path $Work '.eghelper-build-work'
if (-not (Test-Path -LiteralPath $marker -PathType Leaf)) {
  foreach ($stale in $staleNames) {
    $path = Join-Path $Work $stale
    if (Test-Path -LiteralPath $path) { throw "refusing to remove $path`: choose a dedicated -Work directory" }
  }
  New-Item -ItemType File -Path $marker | Out-Null
}
foreach ($stale in $staleNames) {
  $path = Join-Path $Work $stale
  if (Test-Path -LiteralPath $path) { Remove-Item -Recurse -Force -LiteralPath $path }
}
New-Item -ItemType Directory -Force -Path (Join-Path $Work 'src\app'), (Join-Path $Work 'stage'), (Join-Path $Work 'cache') | Out-Null

# 1. Python 3.13.9, isolated in this work directory.
$pyArchive = Join-Path (Join-Path $Dl 'python') $Target
Get-PinnedFile "python/$Target" $pyArchive
Invoke-Exe 'tar' @('-xzf', $pyArchive, '-C', (Join-Path $Work 'src'))
$Py = Join-Path $Work 'src\python\python.exe'
if (-not (Test-Path $Py)) { throw 'Python missing after extraction' }

# 2. Virtual environment with the pinned wheels only.
Invoke-Exe $Py @('-m', 'venv', (Join-Path $Work 'venv'))
$Vp = Join-Path $Work 'venv\Scripts\python.exe'
$pipFiles = @()
foreach ($wheel in $Wheels) {
  $dest = Join-Path (Join-Path $Dl 'wheels') $wheel
  Get-PinnedFile "wheel/$wheel" $dest
  $pipFiles += $dest
}
Invoke-Exe $Vp (@('-m', 'pip', 'install', '--quiet', '--disable-pip-version-check', '--no-input',
    '--no-index', '--no-deps', '--no-cache-dir') + $pipFiles)

# 3. Pinned model repository files at commit 608ae27657690b44f18559a44f68b743e7c5604e.
foreach ($key in ($Pins.Keys | Where-Object { $_ -like 'hf/*' } | Sort-Object)) {
  $dest = Join-Path (Join-Path $Work 'src\app') ($key.Substring(3) -replace '/', '\')
  Get-PinnedFile $key $dest
}

# 3b. The pinned frontend needs espeak-ng.exe on Windows and UTF-8 espeak
# pipes (windows_frontend.patch). The upstream bytes are checked first.
$phonemize = Join-Path $Work 'src\app\code\arz_frontend\phonemize.py'
if ((Get-FileSha256 $phonemize) -ne $Pins['hf/code/arz_frontend/phonemize.py'].Sha256) {
  throw 'frontend bytes differ from the pinned hash'
}
Push-Location (Join-Path $Work 'src\app')
try {
  Invoke-Exe 'git' @('apply', (Join-Path $Here 'windows_frontend.patch'))
} finally {
  Pop-Location
}
if (-not (Select-String -LiteralPath $phonemize -SimpleMatch -Quiet 'name = "espeak-ng.exe" if os.name == "nt"')) { throw 'windows_frontend.patch did not apply' }

# 4. espeak-ng fork source, built for the Windows toolchain. The compat
# shims use __has_include_next, which this MSVC may not define
# (windows_espeak_has_include_next.patch); the pinned archive bytes are the
# ones verified by the download hash above.
$Esrc = Join-Path $Work 'src\espeak-src'
New-Item -ItemType Directory -Force -Path $Esrc | Out-Null
Invoke-Exe 'tar' @('-xzf', (Join-Path $Dl 'hf\espeak-ng-arz.tar.gz'), '-C', $Esrc)
Push-Location $Esrc
try {
  Invoke-Exe 'git' @('apply', (Join-Path $Here 'windows_espeak_has_include_next.patch'))
} finally {
  Pop-Location
}
foreach ($header in @('endian.h', 'getopt.h', 'unistd.h')) {
  $path = Join-Path $Esrc "src\include\compat\$header"
  if (-not (Select-String -LiteralPath $path -SimpleMatch -Quiet '#define __has_include_next(x) 0')) { throw "windows_espeak_has_include_next.patch did not apply to $header" }
}
$Ebuild = Join-Path $Work 'espeak-build'
Invoke-Exe 'cmake' @('-S', $Esrc, '-B', $Ebuild, '-G', $Generator, '-A', 'x64',
  '-DCMAKE_BUILD_TYPE=Release', '-DUSE_LIBPCAUDIO=OFF', '-DUSE_LIBSONIC=OFF',
  '-DUSE_MBROLA=OFF', '-DENABLE_TESTS=OFF') (Join-Path $Work 'espeak-cmake.log')
Invoke-Exe 'cmake' @('--build', $Ebuild, '--config', 'Release', '--target', 'data') (Join-Path $Work 'espeak-build.log')
$espeakBin = Get-ChildItem -Path (Join-Path $Ebuild 'src') -Recurse -File -Filter 'espeak-ng.exe' | Select-Object -First 1
if (-not $espeakBin) { throw 'espeak-ng.exe missing after the build' }
$arzDictFile = Get-ChildItem -Path $Ebuild -Recurse -File -Filter 'arz_dict' | Select-Object -First 1
if (-not $arzDictFile) { throw 'compiled espeak data missing after the build' }
$espeakData = $arzDictFile.Directory.FullName

# 5. Stage: binary, the data the voice reads, and the tools-arz inputs.
$stage = Join-Path $Work 'stage'
$stageSrc = Join-Path $stage 'espeak\src'
$stageData = Join-Path $stage 'espeak\espeak-ng-data'
$stageTools = Join-Path $stage 'tools-arz'
New-Item -ItemType Directory -Force -Path $stageSrc, $stageData, (Join-Path $stageTools 'lexicon') | Out-Null
Copy-Item -Force $espeakBin.FullName (Join-Path $stageSrc 'espeak-ng.exe')
foreach ($name in @('arz_dict', 'en_dict', 'intonations', 'lang', 'phondata', 'phonindex', 'phontab', 'voices')) {
  $source = Join-Path $espeakData $name
  if (-not (Test-Path $source)) { throw "espeak data missing: $name" }
  Copy-Item -Recurse -Force $source (Join-Path $stageData $name)
}
$toolsSource = Join-Path $Esrc 'tools-arz'
foreach ($file in @('paradigms.py', 'gen_rules.py')) {
  Copy-Item -Force (Join-Path $toolsSource $file) (Join-Path $stageTools $file)
}
foreach ($file in @('adjectives.tsv', 'ambiguous.tsv', 'nouns.tsv', 'verbs.tsv', 'words.tsv')) {
  Copy-Item -Force (Join-Path (Join-Path $toolsSource 'lexicon') $file) (Join-Path (Join-Path $stageTools 'lexicon') $file)
}
$arzSha = Get-FileSha256 (Join-Path $stageData 'arz_dict')
$arzPin = $Pins['built/arz_dict'].Sha256
if ($arzSha -ne $arzPin) { throw "arz_dict sha256 $arzSha differs from the recorded $arzPin" }
Write-Host "espeak data arz_dict sha256 $arzSha"

# 6. Prebuilt lexicon cache, built once from the same pinned tree.
$cacheHelper = @'
import glob, sys
sys.path.insert(0, sys.argv[1])
from arz_frontend import lexicon
lexicon.Lexicon(sys.argv[2])._load_dump()
'@
$env:XDG_CACHE_HOME = Join-Path $Work 'cache'
Invoke-Exe $Vp @('-c', $cacheHelper, (Join-Path $Work 'src\app\code'), $toolsSource)
Remove-Item Env:XDG_CACHE_HOME -ErrorAction SilentlyContinue
$zeroTimestamp = @'
import glob, os, sys
paths = glob.glob(os.path.join(sys.argv[1], "arz_frontend", "tags-9-*.tsv.gz"))
if len(paths) != 1:
    raise SystemExit("expected one lexicon cache, found %d" % len(paths))
data = bytearray(open(paths[0], "rb").read())
data[4:8] = bytes(4)
open(paths[0], "wb").write(data)
'@
Invoke-Exe $Vp @('-c', $zeroTimestamp, (Join-Path $Work 'cache'))
$cacheFile = @(Get-ChildItem -Path (Join-Path $Work 'cache\arz_frontend') -Filter 'tags-9-*.tsv.gz')
if ($cacheFile.Count -ne 1) { throw 'lexicon cache was not built' }
Write-Host "lexicon cache $($cacheFile[0].Name)"

# 7. Frozen helper.
$env:APP_DIR = Join-Path $Work 'src\app'
$env:STAGE_DIR = $stage
$env:CACHE_DIR = Join-Path $Work 'cache'
Invoke-Exe $Vp @('-m', 'PyInstaller', '--noconfirm', '--clean', '--distpath', (Join-Path $Work 'dist'),
  '--workpath', (Join-Path $Work 'pyi'), (Join-Path $Here 'eghelper.spec')) (Join-Path $Work 'pyinstaller.log')
$entry = Join-Path $Work 'dist\eghelper\eghelper.exe'
if (-not (Test-Path $entry)) { throw 'eghelper.exe missing after PyInstaller' }

# 8. Package and check. The helper's own licence and notice go in the top
# folder beside manifest.json, before the manifest (and its file count).
$dist = Join-Path $Work 'dist\eghelper'
foreach ($name in @('LICENSE', 'NOTICE')) {
  $source = Join-Path $Here $name
  if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "missing $name beside the build script" }
  Copy-Item -Force -LiteralPath $source -Destination (Join-Path $dist $name)
}
$licences = Join-Path $dist 'licences'
New-Item -ItemType Directory -Force -Path $licences | Out-Null
foreach ($name in @('COPYING', 'COPYING.APACHE', 'COPYING.BSD2', 'COPYING.UCD')) {
  $source = Join-Path $Esrc $name
  if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "espeak source missing $name" }
  Copy-Item -Force -LiteralPath $source -Destination (Join-Path $licences $name)
}
$checker = Join-Path $Here 'check_helper.py'
Invoke-Exe $Vp @($checker, 'manifest', '--dir', $dist, '--target', $Target, '--version', $Version)
$archive = Join-Path $Out "eghelper-$Version-$Target.tar.gz"
if (Test-Path $archive) { Remove-Item -Force $archive }
Invoke-Exe 'tar' @('-czf', $archive, '-C', (Join-Path $Work 'dist'), 'eghelper')
Invoke-Exe $Vp @($checker, 'verify', '--dir', $dist, '--archive', $archive, '--target', $Target,
  '--version', $Version, '--report', (Join-Path $Out "eghelper-$Version-$Target.check.json"))
Write-Host "built $Target in $([math]::Round($(Get-Date).Subtract($start).TotalSeconds, 1)) s"
