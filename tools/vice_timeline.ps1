# Reference timeline from the original game in VICE, started the same way as
# the SNES ROM: load the four blocks straight into memory, jump to the
# cartridge cold start $A00C, run at normal speed and take screenshots at the
# given seconds. Compare with tools\mesen_check.ps1 frames (50 frames = 1 s).
# Usage: powershell -ExecutionPolicy Bypass -File tools\vice_timeline.ps1 [-Seconds "2,8,14"]
param([string]$Seconds = "1,3,8,14,20,26", [string]$OutDir = "build\vice_run")
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$vice = Join-Path $root "GTK3VICE-3.8-win64\GTK3VICE-3.8-win64\bin\xvic.exe"
$out = Join-Path $root $OutDir
New-Item -ItemType Directory -Force $out | Out-Null
Get-ChildItem $out -Filter "v_*.png" | Remove-Item
$cfg = Join-Path $env:TEMP "cheese_vicerc"
if (-not (Test-Path $cfg)) { New-Item -ItemType File $cfg | Out-Null }
$p = Start-Process $vice -PassThru -WindowStyle Minimized -ArgumentList @(
  "-config", $cfg, "-memory", "all",
  "-remotemonitor", "-remotemonitoraddress", "ip4://127.0.0.1:6510")
try {
  Start-Sleep -Seconds 4                      # power on, KERNAL reset, BASIC ready
  $c = New-Object Net.Sockets.TcpClient("127.0.0.1", 6510)
  $s = $c.GetStream(); $w = New-Object IO.StreamWriter($s); $w.AutoFlush = $true
  $buf = New-Object byte[] 65536
  function Send([string]$cmd, [int]$ms = 10000) {
    $w.WriteLine($cmd)
    $sb = ""; $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $ms) {
      if ($s.DataAvailable) { $n = $s.Read($buf, 0, $buf.Length); $sb += [Text.Encoding]::ASCII.GetString($buf, 0, $n)
        if ($sb -match '\(C:\$[0-9a-f]{4}\) $') { break } } else { Start-Sleep -Milliseconds 5 } }
    $sb
  }
  foreach ($b in "2000", "4000", "6000", "a000") {
    $r = Send ("load `"{0}`" 0" -f ((Join-Path $root "$b.prg") -replace '\\', '/'))
    if ($r -match '(?i)error|fail|cannot') { throw "loading $b failed: $r" }
  }
  $w.WriteLine("g a00c")
  $sw = [Diagnostics.Stopwatch]::StartNew()
  foreach ($t in ($Seconds -split ',' | ForEach-Object { [double]$_ })) {
    while ($sw.Elapsed.TotalSeconds -lt $t) { Start-Sleep -Milliseconds 20 }
    [void](Send ("screenshot `"{0}`" 2" -f ((Join-Path $out ('v_{0:00}s.png' -f $t)) -replace '\\', '/')))
    $w.WriteLine("x")
  }
  $w.WriteLine("quit"); $c.Close()
} finally { Start-Sleep 1; if (-not $p.HasExited) { $p.Kill() } }
Get-ChildItem $out -Filter "v_*.png" | ForEach-Object { $_.FullName }
