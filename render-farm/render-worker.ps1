<#
  After Effects render worker for Windows.  Author: Cali (CaliMiller)  License: MIT

  Watches a shared folder for jobs sent by send-render.sh, renders each one with aerender
  from a local copy, and puts the result back on the share.

    powershell -ExecutionPolicy Bypass -File render-worker.ps1 -Root \\NAS\share\render-farm

  Share layout:  incoming\  jobs waiting     done\    finished video + log
                 working\   job in progress  failed\  the job + log, so it can be fixed and re-sent
#>
param(
  [Parameter(Mandatory = $true)][string]$Root,
  [string]$Aerender = "",                       # blank = newest After Effects installed
  [string]$Scratch = (Join-Path ([IO.Path]::GetTempPath()) "render-farm"),
  [string]$Mp4Template = "H.264 - Match Render Settings - 15 Mbps",
  [string]$MovTemplate = "High Quality",
  [string]$RenderSettings = "Best Settings",
  [int]$TimeoutMinutes = 240,                   # give up on a render that hangs
  [switch]$Once,                                # render what's waiting, then exit
  [int]$ShutdownAfterIdleMinutes = 0            # dedicated render VM only: 0 = never shut down
)
$ErrorActionPreference = "Stop"
$utf8 = New-Object System.Text.UTF8Encoding $false

function Say($text) { Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $text) }
function Quote($text) { '"' + $text + '"' }     # job values can't contain quotes; see Read-Job

if (-not $Aerender) {
  $Aerender = Get-ChildItem "$env:ProgramFiles\Adobe\Adobe After Effects *\Support Files\aerender.exe" -ErrorAction SilentlyContinue |
    Sort-Object FullName | Select-Object -Last 1 -ExpandProperty FullName
}
if (-not $Aerender -or -not (Test-Path -LiteralPath $Aerender)) { throw "Can't find aerender.exe. Install After Effects, or pass -Aerender <path>." }

# Two workers on one PC would fight over the same jobs.
$mutex = New-Object System.Threading.Mutex($false, "RadRenderWorker")
try { $mine = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mine = $true }
if (-not $mine) { throw "A render worker is already running on this PC." }

$dirs = @{}
foreach ($d in "incoming", "working", "done", "failed") {
  $dirs[$d] = Join-Path $Root $d
  New-Item -ItemType Directory -Force -Path $dirs[$d] | Out-Null
}

function Read-Job($dir) {
  $job = @{ project = ""; comp = ""; format = "mp4" }
  foreach ($line in [IO.File]::ReadAllLines((Join-Path $dir "job.txt"), $utf8)) {
    $i = $line.IndexOf("=")
    if ($i -gt 0) { $job[$line.Substring(0, $i).Trim()] = $line.Substring($i + 1).Trim() }
  }
  if (-not $job.project -or -not $job.comp) { throw "job.txt needs a project and a comp" }
  if ($job.project -match '["/\\]' -or $job.comp -match '"') { throw "job.txt has a name with characters that aren't allowed" }
  if ($job.format -notin "mp4", "mov") { throw "Unknown format '$($job.format)'. Use mp4 or mov." }
  return $job
}

function Stop-Render($process) {
  # aerender starts After Effects as a child, so stop the whole family.
  if ($env:OS -eq "Windows_NT") { & taskkill.exe /PID $process.Id /T /F 2>&1 | Out-Null }
  else { $process.Kill() }
}

function Invoke-Render($dir, $name) {
  $local = Join-Path $Scratch $name
  if (Test-Path -LiteralPath $local) { Remove-Item -LiteralPath $local -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $Scratch | Out-Null
  $log = Join-Path $dir "render-log.txt"
  try {
    $job = Read-Job $dir
    Copy-Item -LiteralPath $dir -Destination $local -Recurse
    $out = Join-Path $local ("$name." + $job.format)
    $template = $Mp4Template
    if ($job.format -eq "mov") { $template = $MovTemplate }
    $arguments = @("-project", (Quote (Join-Path $local $job.project)), "-comp", (Quote $job.comp),
      "-RStemplate", (Quote $RenderSettings), "-OMtemplate", (Quote $template),
      "-output", (Quote $out), "-v", "ERRORS_AND_PROGRESS", "-close", "DO_NOT_SAVE_CHANGES") -join " "

    $stdout = Join-Path $local "stdout.txt"; $stderr = Join-Path $local "stderr.txt"
    $p = Start-Process -FilePath $Aerender -ArgumentList $arguments -PassThru -NoNewWindow `
      -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    $null = $p.Handle                           # without this, PowerShell 5.1 loses the exit code
    $finished = $p.WaitForExit($TimeoutMinutes * 60000)
    if (-not $finished) { Stop-Render $p; $null = $p.WaitForExit(10000) }
    Start-Sleep -Milliseconds 300
    Get-Content -LiteralPath $stdout, $stderr | Set-Content -LiteralPath $log -Encoding UTF8

    if (-not $finished) { throw "Stopped after $TimeoutMinutes minutes" }
    if ($p.ExitCode -ne 0) { throw "aerender stopped with error code $($p.ExitCode)" }
    # aerender can report success without writing anything, so check for the video itself.
    $file = Get-Item -LiteralPath $out -ErrorAction SilentlyContinue
    if (-not $file -or $file.Length -eq 0) { throw "aerender finished but didn't write a video" }

    $dest = Join-Path $dirs.done $name
    $part = Join-Path $dirs.done ".$name"       # renamed at the end, so nobody sees half a video
    if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Recurse -Force }
    New-Item -ItemType Directory -Path $part | Out-Null
    Copy-Item -LiteralPath $out, $log -Destination $part
    Move-Item -LiteralPath $part -Destination $dest
    Remove-Item -LiteralPath $dir -Recurse -Force
    Say "Done: $name"
  } catch {
    Say "FAILED: $name - $($_.Exception.Message)"
    try {
      Add-Content -LiteralPath $log -Value "`r`nFAILED: $($_.Exception.Message)" -Encoding UTF8
      Move-Item -LiteralPath $dir -Destination (Join-Path $dirs.failed $name)
    } catch { Say "Couldn't move it to failed: $($_.Exception.Message)" }
  } finally {
    if (Test-Path -LiteralPath $local) { Remove-Item -LiteralPath $local -Recurse -Force -ErrorAction SilentlyContinue }
  }
}

try {
  # Anything left in working was cut off by a restart. Don't retry it on its own: if it
  # crashed the PC once, it would do it again forever.
  foreach ($d in @(Get-ChildItem -LiteralPath $dirs.working -Directory)) {
    Add-Content -LiteralPath (Join-Path $d.FullName "render-log.txt") -Value "FAILED: interrupted by a restart. Send it again." -Encoding UTF8
    Move-Item -LiteralPath $d.FullName -Destination (Join-Path $dirs.failed $d.Name)
    Say "FAILED: $($d.Name) - interrupted by a restart"
  }

  Say "Watching $($dirs.incoming) with $Aerender"
  $idleSince = Get-Date
  while ($true) {
    $next = $null
    try {
      $next = Get-ChildItem -LiteralPath $dirs.incoming -Directory |
        Where-Object { $_.Name -notlike ".*" -and (Test-Path -LiteralPath (Join-Path $_.FullName "job.txt")) } |
        Sort-Object Name | Select-Object -First 1
      if ($next) {
        $dir = Join-Path $dirs.working $next.Name
        Move-Item -LiteralPath $next.FullName -Destination $dir
        Say "Rendering: $($next.Name)"
        Invoke-Render $dir $next.Name
        $idleSince = Get-Date
        continue
      }
    } catch { Say "Can't use the share right now: $($_.Exception.Message)" }
    if ($Once) { break }
    if ($ShutdownAfterIdleMinutes -gt 0 -and ((Get-Date) - $idleSince).TotalMinutes -ge $ShutdownAfterIdleMinutes) {
      Say "Nothing left to render. Shutting down."
      Stop-Computer -Force
      break
    }
    Start-Sleep -Seconds 10
  }
} finally { $mutex.ReleaseMutex() }
