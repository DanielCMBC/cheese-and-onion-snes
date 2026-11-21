# Boot the game in VICE, wait for the title, then log every write to the VIC
# registers ($9000-$900F) for a few frames, with raster line and cycle.
# Also dumps all 64K of memory first.
# Usage: powershell -ExecutionPolicy Bypass -File tools\vic_trace.ps1 [-Hits 200]
param(
  [string]$Out = "build\title",
  [int]$Seconds = 25,
  [int]$Hits = 200,
  [string]$Disk = "vic20_cheese_and_onion_32k.d64"
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$vice = Join-Path $root "GTK3VICE-3.8-win64\GTK3VICE-3.8-win64\bin\xvic.exe"
$base = [IO.Path]::GetFullPath((Join-Path $root $Out))
New-Item -ItemType Directory -Force (Split-Path $base) | Out-Null
$memPath = "$base`_mem.bin"; $logPath = "$base`_vicwrites.txt"
foreach ($f in $memPath, $logPath) { if (Test-Path $f) { Remove-Item $f } }
$cfg = Join-Path $env:TEMP "cheese_vicerc"
if (-not (Test-Path $cfg)) { New-Item -ItemType File $cfg | Out-Null }

$p = Start-Process -FilePath $vice -PassThru -WindowStyle Minimized -ArgumentList @(
  "-config", $cfg, "-memory", "all", "-warp",
  "-remotemonitor", "-remotemonitoraddress", "ip4://127.0.0.1:6510",
  "-autostart", (Join-Path $root $Disk))
$log = New-Object Text.StringBuilder
try {
  Start-Sleep -Seconds $Seconds
  $c = New-Object Net.Sockets.TcpClient("127.0.0.1", 6510)
  $c.ReceiveTimeout = 5000
  $s = $c.GetStream()
  $w = New-Object IO.StreamWriter($s); $w.AutoFlush = $true
  $buf = New-Object byte[] 65536
  function Read-Until([string]$pattern, [int]$ms = 5000) {
    $sb = New-Object Text.StringBuilder
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $ms) {
      if ($s.DataAvailable) {
        $n = $s.Read($buf, 0, $buf.Length)
        [void]$sb.Append([Text.Encoding]::ASCII.GetString($buf, 0, $n))
        if ($sb.ToString() -match $pattern) { break }
      } else { Start-Sleep -Milliseconds 5 }
    }
    return $sb.ToString()
  }
  [void](Read-Until '\(C:\$[0-9a-f]{4}\) $' 3000)
  # Stop right after the IRQ blanks the display (STA $9002 at $46B4, raster 250),
  # so the memory dump and the screenshot belong to the same frame.
  $w.WriteLine("break 46b7"); [void](Read-Until '\(C:\$[0-9a-f]{4}\) $')
  $w.WriteLine("x");          [void](Read-Until '\(C:\$[0-9a-f]{4}\) $')
  $w.WriteLine("delete");     [void](Read-Until '\(C:\$[0-9a-f]{4}\) $')
  $w.WriteLine("bsave `"$($memPath -replace '\\','/')`" 0 0000 ffff")
  [void](Read-Until '\(C:\$[0-9a-f]{4}\) $')
  $w.WriteLine("screenshot `"$(("$base`_shot.png") -replace '\\','/')`" 2")
  [void](Read-Until '\(C:\$[0-9a-f]{4}\) $')
  $w.WriteLine("watch store 9000 900f")
  [void](Read-Until '\(C:\$[0-9a-f]{4}\) $')
  for ($i = 0; $i -lt $Hits; $i++) {
    $w.WriteLine("x")
    $hit = Read-Until '\(C:\$[0-9a-f]{4}\) $'
    $w.WriteLine("m 9000 900f")
    $regs = Read-Until '\(C:\$[0-9a-f]{4}\) $'
    [void]$log.AppendLine("=== HIT $i"); [void]$log.AppendLine($hit.Trim()); [void]$log.AppendLine($regs.Trim())
  }
  $w.WriteLine("delete"); [void](Read-Until '\(C:\$[0-9a-f]{4}\) $')
  $w.WriteLine("quit")
  $c.Close()
} finally {
  Start-Sleep -Seconds 1
  if (-not $p.HasExited) { $p.Kill() }
  [IO.File]::WriteAllText($logPath, $log.ToString())
}
"Memory: $memPath"; "Log: $logPath"
