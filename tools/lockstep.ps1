# Lockstep check: run the original game in VICE and the SNES port in Mesen up to
# the N-th call of the game's raster wait ($2000), dump memory from both, and
# report where the game's RAM differs. Both start from the cartridge cold start.
# Usage: powershell -ExecutionPolicy Bypass -File tools\lockstep.ps1 -Calls 500
param([int]$Calls = 500, [string]$OutDir = "build\lockstep")
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root $OutDir
New-Item -ItemType Directory -Force $out | Out-Null
$viceDump = Join-Path $out "vice_$Calls.bin"
$snesDump = Join-Path $out "snes_$Calls.bin"
foreach ($f in $viceDump, $snesDump) { if (Test-Path $f) { Remove-Item $f } }

# ---- VICE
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
  [void](Send "break 2000")
  if ($Calls -gt 1) { [void](Send ("ignore 1 {0}" -f ($Calls - 1))) }
  $r = Send "g a00c" 180000
  if ($r -notmatch '(?i)2000') { throw "VICE did not reach call $Calls of `$2000: $r" }
  [void](Send ("bsave `"{0}`" 0 0000 ffff" -f ($viceDump -replace '\\', '/')))
  $w.WriteLine("quit"); $c.Close()
} finally { Start-Sleep 1; if (-not $p.HasExited) { $p.Kill() } }

# ---- Mesen (private portable copy, see mesen_check.ps1)
$port = Join-Path $root "build\mesen_portable"
if (-not (Test-Path "$port\Mesen.exe")) { throw "run tools\mesen_check.ps1 once first" }
$lua = Join-Path $out "lockstep.lua"
@"
local calls, want = 0, $Calls
emu.addMemoryCallback(function()
  calls = calls + 1
  if calls == want then
    local f = io.open([[$snesDump]], "wb")
    local part = {}
    for a = 0, 0xFFFF do
      part[#part + 1] = string.char(emu.read(a, emu.memType.snesWorkRam))
      if #part == 4096 then f:write(table.concat(part)) part = {} end
    end
    f:close()
    emu.stop(0)
  end
end, emu.callbackType.exec, 0x7E2000)
"@ | Set-Content $lua -Encoding ascii
$m = Start-Process "$port\Mesen.exe" -PassThru -WindowStyle Minimized -ArgumentList @(
  "--testrunner", (Join-Path $root "build\cheese_and_onion.sfc"), $lua)
if (-not $m.WaitForExit(180000)) { $m.Kill(); throw "Mesen timed out" }
if (-not (Test-Path $snesDump)) { throw "Mesen did not reach call $Calls" }

# ---- compare game RAM (zero page, stack excluded, system area, screen, game image, VIC/colour)
$py = @"
import sys
v=open(r'$viceDump','rb').read(); s=open(r'$snesDump','rb').read()
regions=[('zp',0x0000,0x0100),('0200-03FF',0x0200,0x0400),('1000-1FFF',0x1000,0x2000),
         ('2000-7FFF',0x2000,0x8000),('VIC',0x9000,0x9010),('colour',0x9400,0x9800),('A000-BFFF',0xA000,0xC000)]
patched={0x2000,0x2001,0x2002,0x5D5B,0x5D5C,0x5D5D}
total=0
for name,lo,hi in regions:
    mask=0x0F if name=='colour' else 0xFF
    d=[a for a in range(lo,hi) if a not in patched and (v[a]&mask)!=(s[a]&mask)]
    total+=len(d)
    if d: print('%-10s %4d differ: '%(name,len(d))+' '.join('%04X:%02X/%02X'%(a,v[a]&mask,s[a]&mask) for a in d[:12]))
print('call ${Calls}: %d differing bytes (VICE/SNES)'%total)
"@
$py | python -I -
