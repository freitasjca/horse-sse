@echo off
setlocal EnableDelayedExpansion

REM ============================================================================
REM  build.bat  -  Compile horse-sse conformance tests (Delphi)
REM
REM  Usage:
REM    scripts\build.bat [Release|Debug] [Win64|Win32]
REM
REM  Defaults: Release Win64
REM
REM  Steps:
REM    1. Find and load Delphi environment (rsvars.bat)
REM    2. boss install  -- pulls modules\horse into modules\
REM    3. dcc64/dcc32 HorseSSETests.dpr with -U pointing at src\ + horse
REM
REM  Output: tests\bin\<Platform>\<Config>\HorseSSETests.exe
REM
REM  Set DELPHI_ROOT to skip the auto-detection loop, e.g.:
REM    set DELPHI_ROOT=C:\Program Files (x86)\Embarcadero\Studio\23.0
REM ============================================================================

set CONFIG=%~1
set TARGETPLAT=%~2
if "%CONFIG%"==""     set CONFIG=Release
if "%TARGETPLAT%"=="" set TARGETPLAT=Win64

echo.
echo ============================================================
echo  horse-sse build  (%CONFIG% %TARGETPLAT%)
echo ============================================================

REM ── Step 1: find rsvars.bat ──────────────────────────────────────────────────
REM  rsvars.bat clears the environment variable `Platform`; we keep our choice
REM  in TARGETPLAT (which rsvars does not touch) and restore it afterwards.

if defined DELPHI_ROOT (
    set "RSVARS=%DELPHI_ROOT%\bin\rsvars.bat"
    goto :load_rsvars
)
for %%V in (23.0 22.0 21.0) do (
    set "CANDIDATE=C:\Program Files (x86)\Embarcadero\Studio\%%V\bin\rsvars.bat"
    if exist "!CANDIDATE!" (
        set "RSVARS=!CANDIDATE!"
        goto :load_rsvars
    )
)
echo [ERROR] Cannot find rsvars.bat.  Set DELPHI_ROOT or install Delphi.
exit /b 1

:load_rsvars
echo [build] Loading Delphi environment from %RSVARS%...
call "%RSVARS%"
REM Restore our platform choice -- rsvars may have cleared it.
set TARGETPLAT=%TARGETPLAT%

REM ── Step 2: boss install ─────────────────────────────────────────────────────
set "REPO=%~dp0.."
pushd "%REPO%"
echo [build] Running boss install...
boss install
if errorlevel 1 (
    popd
    echo [ERROR] boss install failed.
    exit /b 1
)
popd

REM ── Step 3: compile ──────────────────────────────────────────────────────────
set "SRC=%REPO%\src"
set "HORSE_SRC=%REPO%\modules\horse\src"
set "OUT=%REPO%\tests\bin\%TARGETPLAT%\%CONFIG%"
set "DCUOUT=%OUT%\dcu"
set "TESTS=%REPO%\tests"

if not exist "%OUT%"    mkdir "%OUT%"
if not exist "%DCUOUT%" mkdir "%DCUOUT%"

if /I "%TARGETPLAT%"=="Win32" (
    set DCC=dcc32
) else (
    set DCC=dcc64
)

echo [build] Compiling with %DCC%...
%DCC% "%TESTS%\HorseSSETests.dpr" ^
    -B ^
    -U"%SRC%;%HORSE_SRC%" ^
    -E"%OUT%" ^
    -N"%DCUOUT%" ^
    -Q

if errorlevel 1 (
    echo [ERROR] Compilation failed.
    exit /b 1
)

echo [build] OK -- %OUT%\HorseSSETests.exe
exit /b 0
