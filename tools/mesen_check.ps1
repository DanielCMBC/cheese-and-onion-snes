# Run the SNES ROM headless in Mesen 2 and save screenshots (and optionally WRAM).
# Uses a private portable copy of Mesen in build\mesen_portable so that your own
# Mesen settings (including its Lua file-access setting) are never changed.
# Usage: powershell -ExecutionPolicy Bypass -File tools\mesen_check.ps1 [-Frames "60,61"] [-Dump build\wram.bin]
param(
  [string]$Rom = "build\cheese_and_onion.sfc",
  [string]$Shot = "build\mesen_shot.png",
  [string]$Frames = "60",
  [string]$Dump = ""
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$port = Join-Path $root "build\mesen_portable"
if (-not (Test-Path "$port\Mesen.exe")) {
  $src = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Directory -Filter "SourMesen.Mesen2*" | Select-Object -First 1)
  if (-not $src) { throw "Mesen 2 not found; install it with: winget install SourMesen.Mesen2" }
  New-Item -ItemType Directory -Force $port | Out-Null
  Copy-Item (Join-Path $src.FullName "Mesen.exe") $port
  # A settings.json beside Mesen.exe makes it portable; allow Lua file writes only here.
  '{ "Debug": { "ScriptWindow": { "AllowIoOsAccess": true, "ScriptTimeout": 5 } } }' | Set-Content "$port\settings.json" -Encoding utf8
}
$shotPath = Join-Path $root $Shot
$shotDir = Split-Path $shotPath
New-Item -ItemType Directory -Force $shotDir | Out-Null
$stem = [IO.Path]::GetFileNameWithoutExtension($shotPath)
Get-ChildItem $shotDir -Filter "$stem*.png" -ErrorAction SilentlyContinue | Remove-Item
$env:MESEN_SHOT = $shotPath
$env:MESEN_FRAMES = $Frames
if ($Dump) { $env:MESEN_DUMP = Join-Path $root $Dump } else { Remove-Item Env:MESEN_DUMP -ErrorAction SilentlyContinue }
$p = Start-Process "$port\Mesen.exe" -PassThru -WindowStyle Minimized -ArgumentList @(
  "--testrunner", (Join-Path $root $Rom), (Join-Path $root "tools\mesen_shot.lua"))
if (-not $p.WaitForExit(180000)) { $p.Kill(); throw "Mesen timed out" }
$made = Get-ChildItem $shotDir -Filter "$stem*.png" -ErrorAction SilentlyContinue
if ($p.ExitCode -ne 0 -or -not $made) { throw "Mesen exited with $($p.ExitCode); no screenshot" }
$made | ForEach-Object { "Screenshot: $($_.FullName)" }
