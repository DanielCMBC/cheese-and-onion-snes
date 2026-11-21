# Reference screenshots of the first level in VICE. VICE's joystick cannot be
# driven from its monitor, so this briefly patches the game's joystick read
# ($B10F: LDA $9111 -> LDA #$DF, i.e. fire held) on the title, restores it,
# and takes screenshots while the level runs. Started like the SNES ROM: the
# four blocks loaded straight into memory, then G A00C.
# Usage: powershell -ExecutionPolicy Bypass -File tools\vice_level.ps1 [-After "4.5,10"]
#        add -CountWaits to measure how often the level calls the raster wait instead
param([string]$OutDir = "build\vice_level", [string]$After = "3.5,4.5,6", [switch]$CountWaits)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$vice = Join-Path $root "GTK3VICE-3.8-win64\GTK3VICE-3.8-win64\bin\xvic.exe"
$out = Join-Path $root $OutDir
New-Item -ItemType Directory -Force $out | Out-Null
Get-ChildItem $out -Filter "*.png" | Remove-Item
$cfg = Join-Path $env:TEMP "cheese_vicerc"
if (-not (Test-Path $cfg)) { New-Item -ItemType File $cfg | Out-Null }
$p = Start-Process $vice -PassThru -WindowStyle Minimized -ArgumentList @(
  "-config", $cfg, "-memory", "1,2,3,5",
  "-remotemonitor", "-remotemonitoraddress", "ip4://127.0.0.1:6510")
try {
  Start-Sleep -Seconds 4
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
    [void](Send ("load `"{0}`" 0" -f ((Join-Path $root "$b.prg") -replace '\\', '/')))
  }
  $w.WriteLine("g a00c")
  Start-Sleep -Seconds 18                     # credits, then the title
  [void](Send ("screenshot `"{0}`" 2" -f ((Join-Path $out "title.png") -replace '\\', '/')))
  [void](Send "> b10f a9 df ea")              # fire held
  $w.WriteLine("x")
  Start-Sleep -Milliseconds 300
  [void](Send "> b10f ad 11 91")              # joystick read restored
  $w.WriteLine("x")
  if ($CountWaits) {
    Start-Sleep -Seconds 9
    [void](Send "break 2000")
    $hits = @(); $targets = @(); $lines = @()
    for ($i = 0; $i -lt 16; $i++) {
      $r = Send "x"
      $m = [regex]::Matches($r, '\s(\d{6,})\s')
      if ($m.Count) { $hits += [long]$m[$m.Count-1].Groups[1].Value }
      $l = [regex]::Match($r, 'exec 2000\)\s+(\d+)')
      if ($l.Success) { $lines += $l.Groups[1].Value }
      $r2 = Send "m 0314 0314"
      $t = [regex]::Match($r2, '>C:0314\s+([0-9a-f]{2})')
      if ($t.Success) { $targets += $t.Groups[1].Value }
    }
    [void](Send "delete")
    "cycle stamps of raster-wait calls: " + ($hits -join ' ')
    "called on VIC line: " + ($lines -join ' ')
    "waiting for (raster/2): " + ($targets -join ' ')
    if ($hits.Count -gt 2) { "frames between calls: " + ((1..($hits.Count-1)) | ForEach-Object { '{0:N2}' -f (($hits[$_]-$hits[$_-1]) / 22152.0) }) -join ' ' }
    $w.WriteLine("quit"); $c.Close(); return
  }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  foreach ($t in ($After -split ',' | ForEach-Object { [double]$_ })) {
    while ($sw.Elapsed.TotalSeconds -lt $t) { Start-Sleep -Milliseconds 20 }
    [void](Send ("screenshot `"{0}`" 2" -f ((Join-Path $out ('level_{0}s.png' -f $t)) -replace '\\', '/')))
    $w.WriteLine("x")
  }
  $w.WriteLine("quit"); $c.Close()
} finally { Start-Sleep 1; if (-not $p.HasExited) { $p.Kill() } }
Get-ChildItem $out -Filter "*.png" | ForEach-Object { $_.FullName }
