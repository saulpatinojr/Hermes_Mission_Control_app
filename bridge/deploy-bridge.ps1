<#
.SYNOPSIS
  Installs or updates the Mission Control bridge on the Hermes host.

.DESCRIPTION
  Run this on the host, from a checkout of the repository:

    powershell -ExecutionPolicy Bypass -File bridge\deploy-bridge.ps1 -Restart -TaskName KodaBridge

  In order, it:
    1. checks that the six bridge files are in the source folder and compile;
    2. checks that the hermes command is a real executable (the bridge starts
       it directly and refuses a .cmd or .bat file);
    3. backs up the files it is about to replace;
    4. copies bridge.py, settings.py, pairing.py, doctor.py,
       native_push_sender.py and native_push_apns.py together and confirms
       each copy by checksum;
    5. runs the read-only setup check (doctor.py);
    6. with -RotateToken, replaces the shared token (see below);
    7. with -Restart, restarts the bridge and confirms /api/health.

  Nothing is copied if step 1 or 2 fails. The token is never printed.

.PARAMETER SourceDir
  Folder holding the new bridge files. Defaults to this script's folder.

.PARAMETER TargetDir
  Folder the bridge runs from. Defaults to mission-control-bridge in the
  user's home folder.

.PARAMETER RotateToken
  Windows only. Creates a new shared token, stores it in the user
  environment variable BRIDGE_TOKEN, puts it on the clipboard, and installs
  the launcher that reads the token from that variable (the old launcher may
  hold the old token as text, so it is removed, not backed up). Every client
  that uses the shared token must be given the new one afterwards. Use this
  if the old token was ever opened in a web address.

.PARAMETER Restart
  Windows only. Restarts the scheduled task that runs the bridge, then
  checks /api/health. The task is found by looking for one whose action
  mentions run-bridge or the bridge folder; name it with -TaskName if the
  search finds none or more than one.

.PARAMETER TaskName
  The scheduled task that runs the bridge, for example KodaBridge. Used
  with -Restart.

.PARAMETER Force
  Copy the files even if the hermes check fails. Reading tasks still works
  without hermes; creating and changing tasks does not.
#>
[CmdletBinding()]
param(
    [string]$SourceDir,
    [string]$TargetDir = (Join-Path $HOME 'mission-control-bridge'),
    [switch]$RotateToken,
    [switch]$Restart,
    [string]$TaskName,
    [switch]$Force
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$BridgeFiles = @('bridge.py', 'settings.py', 'pairing.py', 'doctor.py',
    'native_push_sender.py', 'native_push_apns.py')
$ExpectedProtocol = 1
# Windows PowerShell 5.1 has no $IsWindows; it only runs on Windows.
$OnWindows = (-not (Test-Path variable:IsWindows)) -or $IsWindows

function Write-Step([string]$Text) { Write-Host "== $Text" }
function Stop-Deploy([string]$Text) { Write-Host "STOPPED: $Text" -ForegroundColor Red; exit 1 }

function Get-UserSetting([string]$Name) {
    # The launcher reads the user environment, which a shell opened earlier
    # may not reflect, so look there as well as in this process.
    $value = [Environment]::GetEnvironmentVariable($Name, 'Process')
    if (-not $value -and $OnWindows) { $value = [Environment]::GetEnvironmentVariable($Name, 'User') }
    return $value
}

function Get-BridgeHealth([int]$Port) {
    try {
        return Invoke-RestMethod -Uri "http://127.0.0.1:$Port/api/health" -TimeoutSec 5
    } catch {
        return $null
    }
}

if (($RotateToken -or $Restart) -and -not $OnWindows) {
    Stop-Deploy '-RotateToken and -Restart work on the Windows host only. Nothing was copied.'
}

# --- 1. Source files ---------------------------------------------------------
Write-Step 'Checking the new bridge files'
if (-not $SourceDir) {
    # Default to this script's own folder. When the script is started with a
    # relative path, Windows PowerShell 5.1 can report that path relative to
    # a folder the user's profile moved to, so try each starting folder and
    # keep the one that actually holds the bridge.
    $scriptPath = $MyInvocation.MyCommand.Path
    if (-not $scriptPath) { $scriptPath = $PSCommandPath }
    $candidates = @()
    if ($scriptPath) {
        if ([IO.Path]::IsPathRooted($scriptPath)) {
            $candidates += (Split-Path -Parent $scriptPath)
        } else {
            $candidates += (Split-Path -Parent (Join-Path ([Environment]::CurrentDirectory) $scriptPath))
            $candidates += (Split-Path -Parent (Join-Path (Get-Location).ProviderPath $scriptPath))
        }
    }
    if ($PSScriptRoot) { $candidates += $PSScriptRoot }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $candidate 'bridge.py') -PathType Leaf) { $SourceDir = $candidate; break }
    }
    if (-not $SourceDir) {
        Stop-Deploy 'Could not find the folder holding bridge.py. Pass it with -SourceDir.'
    }
}
if (-not (Test-Path -LiteralPath $SourceDir -PathType Container)) {
    Stop-Deploy "The source folder does not exist: $SourceDir"
}
$SourceDir = (Resolve-Path -LiteralPath $SourceDir).ProviderPath
foreach ($name in $BridgeFiles) {
    if (-not (Test-Path -LiteralPath (Join-Path $SourceDir $name) -PathType Leaf)) {
        Stop-Deploy "$name is missing from $SourceDir. All six files are copied together."
    }
}
if (Test-Path -LiteralPath $TargetDir) {
    if ((Resolve-Path -LiteralPath $TargetDir).Path -eq $SourceDir) {
        Stop-Deploy 'The source and target folders are the same folder.'
    }
}

$python = $null
foreach ($candidate in @('python', 'python3')) {
    $found = Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { $python = $found.Path; break }
}
if (-not $python) { Stop-Deploy 'Python was not found on PATH.' }

# No double quotes in this Python: Windows PowerShell 5.1 strips them from
# arguments passed to a program, which turned "utf-8" into a bare name.
$compileCheck = 'import sys; [compile(open(p, encoding=''utf-8'').read(), p, ''exec'') for p in sys.argv[1:]]'
$sourcePaths = $BridgeFiles | ForEach-Object { Join-Path $SourceDir $_ }
& $python -c $compileCheck @sourcePaths
if ($LASTEXITCODE -ne 0) { Stop-Deploy 'A bridge file does not compile. Nothing was copied.' }
Write-Host '   six files present and valid'

# --- 2. The hermes command ---------------------------------------------------
Write-Step 'Checking the hermes command'
$hermesProblem = $null
$hermes = Get-UserSetting 'BRIDGE_HERMES_BIN'
if (-not $hermes) {
    $found = Get-Command hermes -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { $hermes = $found.Path }
}
if (-not $hermes) {
    $hermesProblem = 'the hermes command was not found on PATH and BRIDGE_HERMES_BIN is not set.'
} elseif (-not (Test-Path -LiteralPath $hermes -PathType Leaf)) {
    $hermesProblem = "the configured hermes command is not a file: $hermes"
} elseif ($OnWindows -and ($hermes -match '\.(cmd|bat)$')) {
    $hermesProblem = "hermes resolves to a batch file ($hermes). The bridge will not run it. " +
        "Set the user environment variable BRIDGE_HERMES_BIN to the real executable " +
        "(for example the hermes.exe in your Python Scripts folder)."
}
if ($hermesProblem) {
    if (-not $Force) {
        Stop-Deploy "$hermesProblem Nothing was copied. Fix this, or re-run with -Force to deploy anyway (reading tasks works; creating and changing tasks will not)."
    }
    Write-Host "   WARNING: $hermesProblem Continuing because -Force was given." -ForegroundColor Yellow
} else {
    Write-Host "   hermes is an executable: $hermes"
}

# --- 3. Backup ---------------------------------------------------------------
if (-not (Test-Path -LiteralPath $TargetDir)) {
    New-Item -ItemType Directory -Path $TargetDir | Out-Null
}
$TargetDir = (Resolve-Path -LiteralPath $TargetDir).Path
$existing = @($BridgeFiles | Where-Object { Test-Path -LiteralPath (Join-Path $TargetDir $_) })
$backupDir = $null
if ($existing.Count -gt 0) {
    $backupDir = Join-Path (Join-Path $TargetDir 'backup') (Get-Date -Format 'yyyyMMdd-HHmmss')
    Write-Step "Backing up $($existing.Count) current file(s) to $backupDir"
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    foreach ($name in $existing) {
        Copy-Item -LiteralPath (Join-Path $TargetDir $name) -Destination (Join-Path $backupDir $name)
    }
}

# --- 4. Copy -----------------------------------------------------------------
Write-Step "Copying the bridge to $TargetDir"
foreach ($name in $BridgeFiles) {
    $from = Join-Path $SourceDir $name
    $to = Join-Path $TargetDir $name
    Copy-Item -LiteralPath $from -Destination $to -Force
    if ((Get-FileHash -LiteralPath $from -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $to -Algorithm SHA256).Hash) {
        Stop-Deploy "$name did not copy correctly. Restore from $backupDir."
    }
    Write-Host "   $name"
}

# --- 5. Read-only setup check ------------------------------------------------
Write-Step 'Running the setup check (doctor.py)'
& $python (Join-Path $TargetDir 'doctor.py') --skip-port-check
$doctorPassed = ($LASTEXITCODE -eq 0)
if (-not $doctorPassed) {
    Write-Host '   The setup check reported a required problem (see above).' -ForegroundColor Yellow
    if ($backupDir) { Write-Host "   To go back: copy the files in $backupDir over $TargetDir and restart." }
}

# --- 6. Token rotation -------------------------------------------------------
if ($RotateToken) {
    Write-Step 'Replacing the shared token'
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $rng.Dispose()
    $token = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    [Environment]::SetEnvironmentVariable('BRIDGE_TOKEN', $token, 'User')
    Set-Clipboard -Value $token
    $token = $null
    Copy-Item -LiteralPath (Join-Path $SourceDir 'run-bridge.ps1') -Destination (Join-Path $TargetDir 'run-bridge.ps1') -Force
    Write-Host '   New token saved to the BRIDGE_TOKEN user variable and copied to the clipboard.'
    Write-Host '   The launcher now reads the token from that variable.'
    Write-Host '   Paste the new token into each connection that used the old one, then clear the clipboard.'
    if (-not $Restart) { Write-Host '   The old token keeps working until the bridge is restarted.' -ForegroundColor Yellow }
}

# --- 7. Restart and confirm --------------------------------------------------
$port = 8791
$configuredPort = Get-UserSetting 'BRIDGE_PORT'
if ($configuredPort -match '^\d+$') { $port = [int]$configuredPort }

if ($Restart) {
    Write-Step 'Restarting the bridge'
    if ($TaskName) {
        $tasks = @(Get-ScheduledTask | Where-Object { $_.TaskName -eq $TaskName })
        if ($tasks.Count -ne 1) {
            Stop-Deploy "Found $($tasks.Count) scheduled tasks named '$TaskName' (expected one). The files are in place; restart the bridge by hand."
        }
    } else {
        # The task may run run-bridge.ps1 directly or through a launcher (for
        # example a .vbs started by wscript), so match on the launcher name or
        # the bridge folder. Not every kind of task action has a program and
        # arguments, so read those properties only where they exist.
        $folderName = Split-Path -Leaf $TargetDir
        $tasks = @(Get-ScheduledTask | Where-Object {
            $text = ''
            foreach ($action in @($_.Actions)) {
                foreach ($property in @('Execute', 'Arguments', 'WorkingDirectory')) {
                    $found = $action.PSObject.Properties[$property]
                    if ($found -and $found.Value) { $text += " $($found.Value)" }
                }
            }
            $text -and ($text.ToLower().Contains('run-bridge') -or $text.ToLower().Contains($folderName.ToLower()))
        })
        if ($tasks.Count -ne 1) {
            Stop-Deploy "Found $($tasks.Count) scheduled tasks that run the bridge (expected one). The files are in place; re-run with -Restart -TaskName <task name>, or restart the bridge by hand."
        }
    }
    $task = $tasks[0]
    Stop-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath
    # Ending the task can leave the Python process running; end the one
    # started from this folder so the new files are loaded.
    $bridgePath = Join-Path $TargetDir 'bridge.py'
    Get-CimInstance Win32_Process -Filter "Name like 'python%'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($bridgePath) } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Start-Sleep -Seconds 2
    Start-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath
    $health = $null
    for ($i = 0; $i -lt 20 -and -not $health; $i++) {
        Start-Sleep -Seconds 1
        $health = Get-BridgeHealth $port
    }
    if (-not $health) {
        Stop-Deploy "The bridge did not answer on port $port after the restart. Look at bridge-run.log in $TargetDir."
    }
} else {
    $health = Get-BridgeHealth $port
}

Write-Step 'Result'
if ($health) {
    $reported = $null
    if ($health.PSObject.Properties.Name -contains 'protocol_version') { $reported = $health.protocol_version }
    if ($reported -eq $ExpectedProtocol) {
        Write-Host "   The running bridge is the new version (protocol $reported)." -ForegroundColor Green
    } else {
        Write-Host '   A bridge is running, but it is still the old version. Restart it (or re-run with -Restart).' -ForegroundColor Yellow
    }
} else {
    Write-Host "   No bridge is answering on port $port. Start it to use the new files."
}
if (-not $doctorPassed) { exit 1 }
exit 0
