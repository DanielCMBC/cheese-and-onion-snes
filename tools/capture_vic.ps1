# Boot the game in VICE, wait for the title screen, and dump all 64K of the
# VIC-20 address space (RAM, VIC registers, colour RAM) to a file.
# Usage: powershell -File tools\capture_vic.ps1 [-Out build\title_mem.bin] [-Seconds 25]
param(
  [string]$Out = "build\title_mem.bin",
  [int]$Seconds = 25,
  [string]$Disk = "vic20_cheese_and_onion_32k.d64"
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$vice = Join-Path $root "GTK3VICE-3.8-win64\GTK3VICE-3.8-win64\bin\xvic.exe"
$outPath = [IO.Path]::GetFullPath((Join-Path $root $Out))
New-Item -ItemType Directory -Force (Split-Path $outPath) | Out-Null
if (Test-Path $outPath) { Remove-Item $outPath }
$cfg = Join-Path $env:TEMP "cheese_vicerc"
if (-not (Test-Path $cfg)) { New-Item -ItemType File $cfg | Out-Null }

$p = Start-Process -FilePath $vice -PassThru -WindowStyle Minimized -ArgumentList @(
  "-config", $cfg, "-memory", "all", "-warp",
  "-remotemonitor", "-remotemonitoraddress", "ip4://127.0.0.1:6510",
  "-autostart", (Join-Path $root $Disk))
try {
  Start-Sleep -Seconds $Seconds
  $c = New-Object Net.Sockets.TcpClient("127.0.0.1", 6510)
  $s = $c.GetStream()
  $w = New-Object IO.StreamWriter($s); $w.AutoFlush = $true
  $vicePath = $outPath -replace '\\', '/'
  $w.WriteLine("bsave `"$vicePath`" 0 0000 ffff")
  for ($i = 0; $i -lt 40 -and -not (Test-Path $outPath); $i++) { Start-Sleep -Milliseconds 250 }
  Start-Sleep -Milliseconds 500
  $w.WriteLine("quit")
  $c.Close()
} finally {
  Start-Sleep -Seconds 1
  if (-not $p.HasExited) { $p.Kill() }
}
if (Test-Path $outPath) { "Saved $((Get-Item $outPath).Length) bytes to $outPath" } else { throw "dump failed" }
