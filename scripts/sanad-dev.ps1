[CmdletBinding()]
param(
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]] $SanadArgs = @()
)

if (-not $SanadArgs) {
  $SanadArgs = [string[]]@()
} elseif ($SanadArgs -isnot [array]) {
  $SanadArgs = [string[]]@($SanadArgs)
} else {
  $SanadArgs = [string[]]$SanadArgs
}

$ErrorActionPreference = 'Stop'
$FvmVersion = '4.1.2'
$FvmChecksums = @{
  'windows-x64' = '9a18b4daac98dac3c3230ff67ccc644d5a7875d1fc09fb7d848cb2900b9478b8'
  'windows-arm64' = '05f8aba2e8d96c26eef054396e7c24c6ace6ca0758c2e0eed1921c18e17202da'
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectDir = Split-Path -Parent $ScriptDir
$CallerDir = (Get-Location).Path
$gitRoot = $null
$gitRootResolved = $false
try {
  $gitRoot = (& git -C $CallerDir rev-parse --show-toplevel 2>$null)
  $gitRootResolved = $LASTEXITCODE -eq 0 -and $gitRoot
} catch {
  $gitRoot = $null
}
if ($gitRootResolved) {
  if (Test-Path (Join-Path $gitRoot 'sanad-agent/scripts/sanad_dev.dart')) {
    $ProjectDir = Join-Path $gitRoot 'sanad-agent'
  } elseif (Test-Path (Join-Path $gitRoot 'scripts/sanad_dev.dart')) {
    $ProjectDir = $gitRoot
  }
}
$resolvedWrapper = Join-Path $ProjectDir 'scripts/sanad-dev.ps1'
if (-not [string]::Equals(
    [IO.Path]::GetFullPath($MyInvocation.MyCommand.Path),
    [IO.Path]::GetFullPath($resolvedWrapper),
    [StringComparison]::OrdinalIgnoreCase
  ) -and (Test-Path $resolvedWrapper)) {
  & $resolvedWrapper @SanadArgs
  exit $LASTEXITCODE
}

$command = if ($SanadArgs.Count -gt 0) { $SanadArgs[0].ToLowerInvariant() } else { '' }
$force = $SanadArgs -contains '--force'

function Write-Stage([string] $Name, [string] $Status) {
  Write-Host ("{0,-38} {1}" -f $Name, $Status)
}

function Show-SanadHelp {
  Write-Host @'
Sanad development launcher

Usage:
  sanad-dev                         Show this help without changing the environment.
  sanad-dev install [--force]       Install/verify FVM, pinned Flutter, and the user command.
  sanad-dev setup [--force]         Ensure install, resolve every package, and prepare native dictation.
  sanad-dev run [all|agent|client]  Ensure install/setup, then launch the requested runtime.
  sanad-dev <runtime-command>       Run status, logs, restart, reload, stop, doctor, or switch.

Official source run:
  sanad-dev run
'@
}

function Invoke-LiveProcessStage(
  [string] $Name,
  [string] $Executable,
  [string[]] $Arguments,
  [string] $WorkingDirectory
) {
  Write-Host "`n==> $Name"
  $watch = [Diagnostics.Stopwatch]::StartNew()
  Push-Location $WorkingDirectory
  try {
    & $Executable @Arguments | Out-Host
    $code = [int]$LASTEXITCODE
  } finally {
    Pop-Location
    $watch.Stop()
  }
  if ($code -ne 0) {
    Write-Stage $Name "failed ($([int]$watch.Elapsed.TotalSeconds)s)"
    throw "$Name failed with exit code $code."
  }
  Write-Stage $Name "ready ($([int]$watch.Elapsed.TotalSeconds)s)"
}

function Ensure-UserBinPath([string] $BinRoot) {
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  $parts = @($userPath -split ';' | Where-Object { $_ })
  if ($parts -notcontains $BinRoot) {
    [Environment]::SetEnvironmentVariable('Path', (($parts + $BinRoot) -join ';'), 'User')
    Write-Host "PATH updated for new terminals: $BinRoot"
  }
  if (($env:Path -split ';') -notcontains $BinRoot) {
    $env:Path = "$BinRoot;$env:Path"
  }
}

function Ensure-Fvm {
  $existing = Get-Command fvm -ErrorAction SilentlyContinue
  if ($existing) { return $existing.Source }

  $arch = if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64') { 'arm64' } else { 'x64' }
  $platform = "windows-$arch"
  $checksum = $FvmChecksums[$platform]
  if (-not $checksum) { throw "Unsupported Windows architecture: $arch" }

  $installRoot = Join-Path $env:LOCALAPPDATA 'SanadDev/fvm'
  $binRoot = Join-Path $env:LOCALAPPDATA 'SanadDev/bin'
  $archive = Join-Path ([System.IO.Path]::GetTempPath()) "fvm-$FvmVersion-$platform.zip"
  $url = "https://github.com/leoafarias/fvm/releases/download/$FvmVersion/fvm-$FvmVersion-$platform.zip"
  $name = "Installing verified FVM $FvmVersion"
  Write-Host "`n==> $name"
  $watch = [Diagnostics.Stopwatch]::StartNew()
  try {
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $archive
    $actual = (Get-FileHash -Algorithm SHA256 $archive).Hash.ToLowerInvariant()
    if ($actual -ne $checksum) { throw 'FVM archive checksum verification failed.' }
    if (Test-Path $installRoot) { Remove-Item -Recurse -Force $installRoot }
    New-Item -ItemType Directory -Force -Path $installRoot, $binRoot | Out-Null
    Expand-Archive -Force -Path $archive -DestinationPath $installRoot
    Remove-Item -Force $archive
    $fvmExe = Get-ChildItem -Recurse -File $installRoot -Filter 'fvm.exe' | Select-Object -First 1
    if (-not $fvmExe) { throw 'The verified FVM archive did not contain fvm.exe.' }
    Copy-Item -Force $fvmExe.FullName (Join-Path $binRoot 'fvm.exe')
    Ensure-UserBinPath $binRoot
  } catch {
    $watch.Stop()
    Write-Stage $name "failed ($([int]$watch.Elapsed.TotalSeconds)s)"
    throw
  }
  $watch.Stop()
  Write-Stage $name "ready ($([int]$watch.Elapsed.TotalSeconds)s)"
  return (Join-Path $binRoot 'fvm.exe')
}

function Ensure-Flutter([string] $FvmPath) {
  $flutterPin = (Get-Content -Raw (Join-Path $ProjectDir '.fvmrc') | ConvertFrom-Json).flutter
  Push-Location $ProjectDir
  $ready = $false
  try {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
      & $FvmPath spawn $flutterPin --version *> $null
      $ready = $LASTEXITCODE -eq 0
    } catch {
      $ready = $false
    } finally {
      $ErrorActionPreference = $prevEap
    }
  } finally {
    Pop-Location
  }
  if ($ready) { return }
  Invoke-LiveProcessStage "Installing Flutter $flutterPin" $FvmPath @('install', $flutterPin) $ProjectDir
}

function Install-Shim([bool] $AllowExisting) {
  $binRoot = Join-Path $env:LOCALAPPDATA 'SanadDev/bin'
  New-Item -ItemType Directory -Force -Path $binRoot | Out-Null
  $shim = Join-Path $binRoot 'sanad-dev.cmd'
  $expected = "@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"$ProjectDir\scripts\sanad-dev.ps1`" %*`r`n"
  if (Test-Path $shim) {
    $current = Get-Content -Raw $shim
    if ($current -eq $expected) { return }
    if ($AllowExisting) { return }
    if (-not $force) {
      throw "sanad-dev already belongs to another checkout: $shim. Re-run install --force to replace it."
    }
  }
  $name = 'Installing sanad-dev command'
  Write-Host "`n==> $name"
  $watch = [Diagnostics.Stopwatch]::StartNew()
  Ensure-UserBinPath $binRoot
  Set-Content -NoNewline -Encoding Ascii -Path $shim -Value $expected
  $watch.Stop()
  Write-Stage $name "ready ($([int]$watch.Elapsed.TotalSeconds)s)"
}

function Ensure-Dependencies([string] $FvmPath) {
  $flutterPin = (Get-Content -Raw (Join-Path $ProjectDir '.fvmrc') | ConvertFrom-Json).flutter
  $stampRoot = Join-Path $ProjectDir '.dart_tool/sanad-dev'
  New-Item -ItemType Directory -Force -Path $stampRoot | Out-Null
  $lockFiles = @(
    (Join-Path $ProjectDir 'release/contract/pubspec.lock'),
    (Join-Path $ProjectDir 'scripts/sanad_dev/pubspec.lock'),
    (Join-Path $ProjectDir 'agent/pubspec.lock'),
    (Join-Path $ProjectDir 'client/pubspec.lock')
  )
  $fingerprintText = ($flutterPin + ':' + (($lockFiles | ForEach-Object { (Get-FileHash -Algorithm SHA256 $_).Hash }) -join ':'))
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    $fingerprint = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($fingerprintText)) | ForEach-Object { $_.ToString('x2') })
  } finally {
    $sha.Dispose()
  }
  $stamp = Join-Path $stampRoot 'setup.stamp'
  $packagesReady = (Test-Path (Join-Path $ProjectDir 'release/contract/.dart_tool/package_config.json')) -and
    (Test-Path (Join-Path $ProjectDir 'scripts/sanad_dev/.dart_tool/package_config.json')) -and
    (Test-Path (Join-Path $ProjectDir 'agent/.dart_tool/package_config.json')) -and
    (Test-Path (Join-Path $ProjectDir 'client/.dart_tool/package_config.json'))
  if ((Test-Path $stamp) -and (Get-Content -Raw $stamp) -eq $fingerprint -and $packagesReady) { return }

  Invoke-LiveProcessStage 'Resolving Release Contract dependencies' $FvmPath @('dart', 'pub', 'get') (Join-Path $ProjectDir 'release/contract')
  Invoke-LiveProcessStage 'Resolving sanad-dev dependencies' $FvmPath @('dart', 'pub', 'get') (Join-Path $ProjectDir 'scripts/sanad_dev')
  Invoke-LiveProcessStage 'Resolving Agent dependencies' $FvmPath @('dart', 'pub', 'get') (Join-Path $ProjectDir 'agent')
  Invoke-LiveProcessStage 'Resolving Client dependencies' $FvmPath @('flutter', 'pub', 'get') (Join-Path $ProjectDir 'client')
  Set-Content -NoNewline -Path $stamp -Value $fingerprint
}

# Every file of one package that can change the compiled runtime CLI.
#
# Mirrors CompiledCliCache._packageInputs in the Dart CLI: both pubspecs, the
# lib/bin Dart trees, and every hook file, because a native build hook changes
# the artifact without changing any Dart source.
function Get-RuntimeCliPackageInputs([string] $PackageRoot) {
  $inputs = @()
  foreach ($name in @('pubspec.yaml', 'pubspec.lock')) {
    $file = Join-Path $PackageRoot $name
    if (Test-Path -PathType Leaf -Path $file) { $inputs += $file }
  }
  foreach ($name in @('lib', 'bin')) {
    $directory = Join-Path $PackageRoot $name
    if (Test-Path -PathType Container -Path $directory) {
      $inputs += @(Get-ChildItem -File -Recurse -Path $directory -Filter '*.dart' | ForEach-Object { $_.FullName })
    }
  }
  $hook = Join-Path $PackageRoot 'hook'
  if (Test-Path -PathType Container -Path $hook) {
    $inputs += @(Get-ChildItem -File -Recurse -Path $hook | ForEach-Object { $_.FullName })
  }
  return $inputs
}

function Get-RuntimeCliPathDependencies([string] $PackageRoot) {
  $pubspec = Join-Path $PackageRoot 'pubspec.yaml'
  if (-not (Test-Path -PathType Leaf -Path $pubspec)) { return @() }
  return @(
    Select-String -Path $pubspec -Pattern '^\s+path:\s*(\S+)\s*$' -AllMatches |
      ForEach-Object { $_.Matches } |
      ForEach-Object { $_.Groups[1].Value }
  )
}

# The full input closure of the prepared runtime CLI.
#
# A path: dependency such as shared/windows_path is compiled into the CLI, so the
# fingerprint must cover it. Hashing only scripts/sanad_dev would keep the recorded
# stamp matching after a shared/ edit, and run, reset, switch, and apply would then
# execute code the developer no longer has.
function Get-RuntimeCliInputs([string] $Root) {
  $queue = New-Object System.Collections.Queue
  $queue.Enqueue($Root)
  $visited = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  [void]$visited.Add($Root)
  $inputs = @()
  while ($queue.Count -gt 0) {
    $current = [string]$queue.Dequeue()
    $inputs += @(Get-RuntimeCliPackageInputs $current)
    foreach ($dependency in (Get-RuntimeCliPathDependencies $current)) {
      $resolved = [IO.Path]::GetFullPath((Join-Path $current $dependency))
      if (-not (Test-Path -PathType Container -Path $resolved)) { continue }
      if ($visited.Add($resolved)) { $queue.Enqueue($resolved) }
    }
  }
  return @($inputs | Sort-Object -Unique)
}

function Get-RuntimeCliFingerprint {
  $packageRoot = Join-Path $ProjectDir 'scripts/sanad_dev'
  $relativeBase = $ProjectDir.TrimEnd([char[]]'\/')
  $fingerprintText = (Get-RuntimeCliInputs $packageRoot | ForEach-Object {
    $path = [string]$_
    $relative = if ($path.StartsWith($relativeBase, [StringComparison]::OrdinalIgnoreCase)) {
      $path.Substring($relativeBase.Length).TrimStart([char[]]'\/')
    } else {
      $path
    }
    "${relative}:$((Get-FileHash -Algorithm SHA256 $path).Hash)"
  }) -join ':'
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    return -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($fingerprintText)) | ForEach-Object { $_.ToString('x2') })
  } finally {
    $sha.Dispose()
  }
}

function Remove-StaleRuntimeCliArtifacts([string] $ArtifactRoot, [string] $ActiveArtifact) {
  Get-ChildItem -File $ArtifactRoot -Filter 'sanad-dev-runtime*.exe' -ErrorAction SilentlyContinue |
    Where-Object { -not [string]::Equals($_.FullName, $ActiveArtifact, [StringComparison]::OrdinalIgnoreCase) } |
    ForEach-Object { Remove-Item -Force $_.FullName -ErrorAction SilentlyContinue }
}

function Ensure-RuntimeCli([string] $FvmPath) {
  $artifactRoot = Join-Path $ProjectDir '.dart_tool/sanad-dev'
  $stamp = Join-Path $artifactRoot 'runtime-cli.stamp'
  New-Item -ItemType Directory -Force -Path $artifactRoot | Out-Null
  $fingerprint = Get-RuntimeCliFingerprint
  $artifact = Join-Path $artifactRoot "sanad-dev-runtime-$fingerprint.exe"
  if (Test-Path $artifact) {
    if (-not (Test-Path $stamp) -or (Get-Content -Raw $stamp) -ne $fingerprint) {
      Set-Content -NoNewline -Path $stamp -Value $fingerprint
    }
    Remove-StaleRuntimeCliArtifacts $artifactRoot $artifact
    return $artifact
  }
  Invoke-LiveProcessStage 'Compiling sanad-dev runtime' $FvmPath @(
    'dart', 'compile', 'exe', 'lib/sanad_dev_cli.dart', '-o', $artifact
  ) (Join-Path $ProjectDir 'scripts/sanad_dev')
  Set-Content -NoNewline -Path $stamp -Value $fingerprint
  Remove-StaleRuntimeCliArtifacts $artifactRoot $artifact
  return $artifact
}

function Invoke-Install([bool] $AllowExistingShim) {
  $fvm = Ensure-Fvm
  Ensure-Flutter $fvm
  Install-Shim $AllowExistingShim
  return $fvm
}

function Invoke-Setup([bool] $AllowExistingShim, [bool] $PrepareDictation = $false) {
  $fvm = Invoke-Install $AllowExistingShim
  Ensure-Dependencies $fvm
  Ensure-RuntimeCli $fvm | Out-Null
  if ($PrepareDictation) { Invoke-DictationPreparation $fvm }
  return $fvm
}

# Prepares the native dictation runtime for this checkout, and waits for it.
#
# `agent/native/<tag>/` is not tracked in git, so a fresh checkout has no
# runtime, and `agent/tool/ensure_native_stt.dart` is the one owner of download,
# build, and verification. `setup` runs it here and reports the tool's own typed
# result; `run` never waits, because the launcher starts the same tool detached
# so the daemon can come up immediately. A failure is dictation-only: it is
# reported with its stage, the durable log, and the managed retry, and never
# fails setup.
function Invoke-DictationPreparation([string] $FvmPath) {
  $agentDir = Join-Path $ProjectDir 'agent'
  $nativeDir = Join-Path $agentDir 'native'
  $log = Join-Path $nativeDir '.stt-prepare.log'
  $name = 'Preparing native dictation'
  New-Item -ItemType Directory -Force -Path $nativeDir | Out-Null
  # The log is the only durable record a failed build leaves behind, so it is
  # kept on every platform, bounded rather than discarded to the null device.
  Bound-DictationLog $log
  if (-not (Test-Path $log)) { New-Item -ItemType File -Path $log | Out-Null }
  $startOffset = (Get-Item $log).Length
  Write-Host "`n==> $name"
  $watch = [Diagnostics.Stopwatch]::StartNew()
  # One appended handle, flushed per line: the build streams into the log as it
  # runs, so an interrupted attempt keeps everything it produced, and memory
  # never holds the whole compiler output.
  $writer = [IO.StreamWriter]::new(
    $log, $true, [Text.UTF8Encoding]::new($false))
  $writer.AutoFlush = $true
  Push-Location $agentDir
  try {
    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
      & $FvmPath dart run tool/ensure_native_stt.dart 2>&1 |
        ForEach-Object {
          # PS 5.1 wraps each stderr line in an ErrorRecord whose ToString()
          # degrades to the exception type; TargetObject keeps the real line.
          if ($_ -is [System.Management.Automation.ErrorRecord]) {
            $writer.WriteLine([string]$_.TargetObject)
          } else {
            $writer.WriteLine("$_")
          }
        }
    } catch {
      $writer.WriteLine(
        "sanad-dev: dictation preparation could not run: $($_.Exception.Message)")
    } finally {
      $ErrorActionPreference = $previousEap
    }
  } finally {
    Pop-Location
    $writer.Dispose()
    $watch.Stop()
  }
  $result = Read-DictationResult $log $startOffset
  $seconds = [int]$watch.Elapsed.TotalSeconds
  if ($result -eq 'ready') {
    Write-Stage $name "ready ($($seconds)s)"
    return
  }
  if ($result -eq 'stale_kept') {
    Write-Stage $name "works, live text needs a rebuild ($($seconds)s)"
    return
  }
  if ($result -eq 'busy') {
    # Another attempt holds the claim. The tool takes over a claim whose owner is
    # gone, so reaching this means that attempt is genuinely live.
    Write-Stage $name "already running ($($seconds)s)"
    Write-Host '  another attempt is preparing dictation; it reports to'
    Write-Host '  agent/native/.stt-prepare.log when it finishes'
    return
  }
  Write-Stage $name "unavailable ($($seconds)s)"
  # Only this attempt's output: a previous attempt's keys must never read as this
  # failure's cause.
  Read-DictationTail $log $startOffset | ForEach-Object { Write-Host $_ }
  Write-Host 'Dictation is unavailable; the Agent runs without it.'
  Write-Host '  log:   agent/native/.stt-prepare.log'
  Write-Host '  retry: sanad-dev setup'
}

# The last lines this attempt wrote, for the failure report.
function Read-DictationTail([string] $Log, [long] $Offset) {
  if (-not (Test-Path $Log)) { return }
  $stream = [IO.File]::Open($Log, 'Open', 'Read', 'ReadWrite')
  try {
    if ($stream.Length -le $Offset) { return }
    [void]$stream.Seek($Offset, [IO.SeekOrigin]::Begin)
    $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false))
    $lines = [Collections.Generic.List[string]]::new()
    while (-not $reader.EndOfStream) {
      $line = $reader.ReadLine()
      if ($null -eq $line) { break }
      $lines.Add($line)
    }
    $tail = [Math]::Max(0, $lines.Count - 12)
    for ($i = $tail; $i -lt $lines.Count; $i++) { $lines[$i] }
  } finally {
    $stream.Dispose()
  }
}

# Resets the durable preparation log to one header line when it outgrew its
# bound, so a repeated retry can never grow it without limit.
function Bound-DictationLog([string] $Log) {
  if ((Test-Path $Log) -and ((Get-Item $Log).Length -gt 1048576)) {
    [IO.File]::WriteAllText(
      $Log,
      "# native dictation preparation log reset: the previous attempt exceeded 1048576 bytes`n",
      [Text.UTF8Encoding]::new($false))
  }
}

# The machine key this attempt ended with, read from its own slice of the log.
#
# Everything before [Offset] belongs to a previous attempt (or to the daemon), so
# parsing only the new bytes keeps a stale `ready` from answering for a failure.
function Read-DictationResult([string] $Log, [long] $Offset) {
  if (-not (Test-Path $Log)) { return '' }
  $stream = [IO.File]::Open($Log, 'Open', 'Read', 'ReadWrite')
  try {
    if ($stream.Length -le $Offset) { return '' }
    [void]$stream.Seek($Offset, [IO.SeekOrigin]::Begin)
    $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false))
    $result = ''
    while (-not $reader.EndOfStream) {
      $line = $reader.ReadLine()
      if ($null -eq $line) { break }
      $trimmed = $line.Trim()
      if ($trimmed.StartsWith('native_stt_result=')) {
        $result = $trimmed.Substring('native_stt_result='.Length).Trim()
      }
    }
    return $result
  } finally {
    $stream.Dispose()
  }
}

function Test-RuntimeCommandToleratesStaleCli {
  param([string] $Command)
  # Stopping, inspecting, and reading logs of an already-running runtime never
  # needs the newest CLI, so these fall back to the last prepared artifact
  # instead of refusing. Every command that can start or mutate a runtime still
  # requires a fresh `setup`.
  return $Command -in @('stop', 'status', 'logs')
}

function Require-RuntimeCli {
  param([string] $Command = '')
  if (-not (Get-Command fvm -ErrorAction SilentlyContinue)) {
    throw 'FVM is not installed. Run: sanad-dev install'
  }
  $artifactRoot = Join-Path $ProjectDir '.dart_tool/sanad-dev'
  $stamp = Join-Path $artifactRoot 'runtime-cli.stamp'
  $packagesReady = (Test-Path (Join-Path $ProjectDir 'release/contract/.dart_tool/package_config.json')) -and
    (Test-Path (Join-Path $ProjectDir 'scripts/sanad_dev/.dart_tool/package_config.json')) -and
    (Test-Path (Join-Path $ProjectDir 'agent/.dart_tool/package_config.json')) -and
    (Test-Path (Join-Path $ProjectDir 'client/.dart_tool/package_config.json'))
  if (-not $packagesReady -or -not (Test-Path $stamp)) {
    throw 'Project runtime is not ready. Run: sanad-dev setup'
  }
  $fingerprint = Get-RuntimeCliFingerprint
  $recorded = (Get-Content -Raw $stamp).Trim()
  # Runtime commands are strictly non-mutating: a stale prepared CLI never
  # triggers a hidden auto-setup. Read-only lifecycle commands use the last
  # prepared artifact; everything else requires a fresh `setup`.
  if ($recorded -ne $fingerprint) {
    if (Test-RuntimeCommandToleratesStaleCli $Command) {
      $prepared = Join-Path $artifactRoot "sanad-dev-runtime-$recorded.exe"
      if (Test-Path $prepared) {
        Write-Warning "Project runtime is stale for $ProjectDir; running the last prepared CLI. Run: sanad-dev setup"
        return $prepared
      }
    }
    throw "Project runtime is stale for $ProjectDir. Run: sanad-dev setup"
  }
  $artifact = Join-Path $artifactRoot "sanad-dev-runtime-$fingerprint.exe"
  if (-not (Test-Path $artifact)) {
    throw 'Project runtime is not ready. Run: sanad-dev setup'
  }
  return $artifact
}

try {
  if ($command -in @('', 'help', '-h', '--help')) {
    Show-SanadHelp
    exit 0
  }
  if ($command -eq 'install') {
    Invoke-Install $false | Out-Null
    exit 0
  }
  if ($command -eq 'setup') {
    Invoke-Setup $true $true | Out-Null
    exit 0
  }
  if ($command -in @('run', 'switch')) {
    # `run` never waits for a build: the launcher starts the same acquisition
    # tool detached so the daemon and Client come up immediately. `setup` above
    # awaits that tool instead, and `switch` prepares nothing because it only
    # moves an already-running runtime group.
    $fvm = Invoke-Setup $true $false
  }
  $runtimeCli = Require-RuntimeCli $command
  [string[]] $runtimeArgs = if ($command -eq 'run') {
    [string[]]@($SanadArgs | Where-Object { $_ -ne '--force' })
  } else {
    [string[]]@($SanadArgs)
  }
  $env:SANAD_DEV_CALLER_DIR = $CallerDir
  # The resolved FVM travels with the launcher: the detached dictation attempt it
  # starts runs through a shell, which does not inherit `$fvm`. Commands that did
  # not bootstrap leave it unset, and the launcher then falls back to `fvm`.
  if ($fvm) { $env:SANAD_DEV_FVM_BIN = $fvm }
  Push-Location (Join-Path $ProjectDir 'client')
  try { & $runtimeCli @runtimeArgs; exit $LASTEXITCODE }
  finally { Pop-Location }
} catch {
  Write-Error "sanad-dev failed: $($_.Exception.Message)"
  exit 1
}
