<#
  live-curl-indy.ps1 -- horse-sse live transport gate over HTTP/1.1 (Indy default)
  Builds SSEDemoIndy.dpr with dcc64, starts it, asserts that curl receives at least
  MIN_EVENTS SSE frames within a 2-second window via plain HTTP/1.1.

  A count >= MIN_EVENTS proves real-time streaming: if the transport were buffering,
  curl's 2 s timeout would expire before any events arrive (the demo sends 10 events
  at 500 ms each = 5 s total).

  Usage:
    .\tests\live-curl-indy.ps1
    $env:HORSE_DIR="C:\...\horse"  ; .\tests\live-curl-indy.ps1

  Environment (all optional):
    DCC64              dcc64.exe path   default: auto-detected from common Delphi paths
    HORSE_DIR          Horse checkout   default: <repos>\horse  (sibling of horse-sse)
    PORT               listen port      default: 19101
    MIN_EVENTS         min data: lines  default: 2
    OUT                output dir       default: %TEMP%\horse-sse-indy-<random>

  Exit codes:
    0  gate passed
    1  gate failed (not enough events, build error, server crash)
    2  skipped (prerequisite missing -- not a failure)

  Requirements:
    * Delphi 10.4 or later (dcc64.exe + standard Indy library in dcc64.cfg)
    * curl.exe on PATH or in System32 (ships with Windows 10 1803+)
    * horse/src and horse-sse/src reachable from HORSE_DIR / script location
#>

$Port      = if ($env:PORT)       { [int]$env:PORT }       else { 19101 }
$MinEvents = if ($env:MIN_EVENTS) { [int]$env:MIN_EVENTS } else { 2 }

$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot   = Split-Path -Parent $ScriptDir
$Repos      = Split-Path -Parent $RepoRoot

$HorseDir   = if ($env:HORSE_DIR) { $env:HORSE_DIR } else { Join-Path $Repos "horse" }

$Out = if ($env:OUT) { $env:OUT } else {
    Join-Path $env:TEMP ("horse-sse-indy-" + [System.IO.Path]::GetRandomFileName())
}
$Program = Join-Path $ScriptDir "SSEDemoIndy.dpr"

# ---- helpers ------------------------------------------------------------------
function Skip([string]$Reason) {
    Write-Host " SKIP -- $Reason"
    exit 2
}

function Fail([string]$Reason) {
    Write-Host ""
    Write-Host " LIVE GATE FAILED -- $Reason"
    Write-Host "(log: $Out)"
    exit 1
}

# ---- find dcc64 ---------------------------------------------------------------
$dcc64 = $null
if ($env:DCC64 -and (Test-Path $env:DCC64)) {
    $dcc64 = $env:DCC64
} else {
    $pf86 = [System.Environment]::GetFolderPath('ProgramFilesX86')
    $pf64 = [System.Environment]::GetFolderPath('ProgramFiles')
    foreach ($base in @($pf86, $pf64)) {
        foreach ($ver in @("23.0", "22.0", "21.0", "20.0")) {
            $candidate = Join-Path $base "Embarcadero\Studio\$ver\bin\dcc64.exe"
            if (Test-Path $candidate) { $dcc64 = $candidate; break }
        }
        if ($dcc64) { break }
    }
}
if (-not $dcc64) {
    Skip "dcc64.exe not found (tried Studio 20-23 under Program Files; set DCC64= env var)"
}

# ---- find curl.exe ------------------------------------------------------------
$curlExe = $null
foreach ($c in @(
    (Join-Path $env:SystemRoot "System32\curl.exe"),
    (Get-Command "curl.exe" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source),
    (Get-Command "curl"     -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)
)) {
    if ($c -and (Test-Path $c -ErrorAction SilentlyContinue)) { $curlExe = $c; break }
}
if (-not $curlExe) { Skip "curl.exe not found (ships with Windows 10 1803+; or install from curl.se)" }

# ---- prerequisite checks ------------------------------------------------------
if (-not (Test-Path $Program))                       { Fail "no demo program at $Program" }
if (-not (Test-Path (Join-Path $HorseDir "src\Horse.pas"))) {
    Skip "no Horse at $HorseDir (set HORSE_DIR= env var)"
}

$HorseSseDir = $RepoRoot
if (-not (Test-Path (Join-Path $HorseSseDir "src\Horse.SSE.Writer.pas"))) {
    Skip "no horse-sse at $HorseSseDir (run this script from inside the horse-sse repo)"
}

# ---- build --------------------------------------------------------------------
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$BuildDir = Join-Path $Out "dcu"
New-Item -ItemType Directory -Force -Path $BuildDir | Out-Null

$unitPath = "$HorseDir\src;$HorseSseDir\src"
$nsPath    = "System;Vcl;Vcl.Imaging;Web;IndyCore;IndyProtocols;IndySystem;Soap;Data;Xml"

Write-Host "=== horse-sse Indy live gate ==="
Write-Host "compiler:  $dcc64"
Write-Host "horse:     $HorseDir"
Write-Host "horse-sse: $HorseSseDir"
Write-Host "port:      $Port"
Write-Host "out:       $Out"
Write-Host ""

Write-Host "--- build ---"
$buildLog = Join-Path $Out "build.log"
& $dcc64 $Program "-U$unitPath" "-NS$nsPath" "-E$Out" "-N0$BuildDir" > $buildLog 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "Build FAILED (dcc64 exit $LASTEXITCODE):"
    Get-Content $buildLog | Select-Object -Last 30
    Fail "dcc64 failed -- see $buildLog"
}
Write-Host "build ok"

$Exe = Join-Path $Out "SSEDemoIndy.exe"
if (-not (Test-Path $Exe)) { Fail "demo binary not found at $Exe" }

# ---- start server -------------------------------------------------------------
Write-Host ""
Write-Host "--- start server ---"
$serverLog    = Join-Path $Out "server.log"
$serverErrLog = Join-Path $Out "server-err.log"
$prevPort = $env:PORT
$env:PORT = "$Port"
$serverProc = Start-Process -FilePath $Exe -PassThru -NoNewWindow `
    -RedirectStandardOutput $serverLog `
    -RedirectStandardError $serverErrLog

try {
    # Wait for /ping to return "pong" (proves Indy HTTP stack is fully ready).
    $ready = $false
    for ($i = 0; $i -lt 40; $i++) {
        $resp = & $curlExe -s --max-time 1 "http://127.0.0.1:$Port/ping" 2>$null
        if ($resp -eq "pong") { $ready = $true; break }
        Start-Sleep -Milliseconds 300
    }
    if (-not $ready) {
        Write-Host "Server log:"
        if (Test-Path $serverLog)    { Get-Content $serverLog }
        if (Test-Path $serverErrLog) { Get-Content $serverErrLog }
        Fail "server did not answer GET /ping within 12 s"
    }
    Write-Host "server ready (pid $($serverProc.Id))"

    # ---- run curl -------------------------------------------------------------
    Write-Host ""
    Write-Host "--- curl --max-time 2 GET /events ---"
    $curlOut = Join-Path $Out "curl.out"
    & $curlExe -sN --max-time 2 "http://127.0.0.1:$Port/events" 2>&1 |
        Out-File -FilePath $curlOut -Encoding utf8

    # ---- assert ---------------------------------------------------------------
    Write-Host ""
    Write-Host "--- captured frames ---"
    if (Test-Path $curlOut) { Get-Content $curlOut }
    Write-Host ""

    $count = 0
    if (Test-Path $curlOut) {
        $count = (Get-Content $curlOut | Where-Object { $_ -match "^data:" }).Count
    }
    Write-Host "data: lines received in 2 s: $count  (need >= $MinEvents)"

    Write-Host "--- server log ---"
    if (Test-Path $serverLog)    { Get-Content $serverLog }
    if (Test-Path $serverErrLog) { Get-Content $serverErrLog }

    if ($count -lt $MinEvents) {
        Fail "$count data: lines in 2 s -- expected >= $MinEvents; events may be buffered or Indy framing broken"
    }

    # Every data: line must have a space after the colon.
    if (Test-Path $curlOut) {
        $malformed = Get-Content $curlOut | Where-Object { $_ -match "^data:[^ ]" }
        if ($malformed) { Fail "malformed data: line (missing space after colon)" }
    }

    Write-Host ""
    Write-Host "==========================================================================="
    Write-Host " LIVE GATE PASSED   ($count data: lines in 2 s, HTTP/1.1 / Indy)"
    Write-Host "==========================================================================="
    exit 0

} finally {
    $env:PORT = $prevPort
    if ($serverProc -and -not $serverProc.HasExited) {
        Stop-Process -Id $serverProc.Id -Force -ErrorAction SilentlyContinue
        $serverProc.WaitForExit(5000) | Out-Null
    }
}
