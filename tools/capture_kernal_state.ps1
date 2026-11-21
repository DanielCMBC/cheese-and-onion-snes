# Capture the machine state the real VIC-20 KERNAL leaves for the game: load the
# four blocks into VICE (32K expansion), start at the cartridge cold start
# $A00C, stop at $A019 right after its four KERNAL calls (RAMTAS, RESTOR,
# IOINIT, CINT), and save all 64K (blocks 1,2,3,5 = 32K expansion). The SNES boot restores zero page, pages
# 2-3, screen/colour RAM and the VIC registers from it and starts at $A019.
# Usage: powershell -ExecutionPolicy Bypass -File tools\capture_kernal_state.ps1
param([string]$Out = "assets\kernal_state.bin")
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$outPath = Join-Path $root $Out
if (Test-Path $outPath) { Remove-Item $outPath }
$vice = Join-Path $root "GTK3VICE-3.8-win64\GTK3VICE-3.8-win64\bin\xvic.exe"
$cfg = Join-Path $env:TEMP "cheese_vicerc"
if (-not (Test-Path $cfg)) { New-Item -ItemType File $cfg | Out-Null }
$p = Start-Process $vice -PassThru -WindowStyle Minimized -ArgumentList @(
  "-config", $cfg, "-memory", "1,2,3,5", "-warp",
  "-remotemonitor", "-remotemonitoraddress", "ip4://127.0.0.1:6510")
try {
  Start-Sleep -Seconds 3
  $c = New-Object Net.Sockets.TcpClient("127.0.0.1", 6510)
  $s = $c.GetStream(); $w = New-Object IO.StreamWriter($s); $w.AutoFlush = $true
  $buf = New-Object byte[] 65536
  function Send([string]$cmd, [int]$ms = 15000) {
    $w.WriteLine($cmd)
    $sb = ""; $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $ms) {
      if ($s.DataAvailable) { $n = $s.Read($buf, 0, $buf.Length); $sb += [Text.Encoding]::ASCII.GetString($buf, 0, $n)
        if ($sb -match '\(C:\$[0-9a-f]{4}\) $') { break } } else { Start-Sleep -Milliseconds 5 } }
    $sb
  }
  foreach ($b in "2000", "4000", "6000", "a000") {
    [void](Send ("load `"{0}`" 0" -f ((Join-Path $root "$b.prg") -replace '\\', '/')))
  }
  [void](Send "break a019")
  $r = Send "g a00c" 60000
  if ($r -notmatch '(?i)a019') { throw "did not stop at `$A019: $r" }
  [void](Send ("bsave `"{0}`" 0 0000 ffff" -f ($outPath -replace '\\', '/')))
  $w.WriteLine("quit"); $c.Close()
} finally { Start-Sleep 1; if (-not $p.HasExited) { $p.Kill() } }
if (-not (Test-Path $outPath)) { throw "no dump written" }
"Saved $outPath"
