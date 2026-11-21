-- Mesen 2 test-runner script: save screenshots at chosen frames, then exit.
-- Usage: Mesen.exe --testrunner rom.sfc tools\mesen_shot.lua   (see tools\mesen_check.ps1)
-- MESEN_SHOT   output path; with several frames, "_<frame>" goes before ".png"
-- MESEN_FRAMES comma-separated frame numbers (default 60)
-- MESEN_DUMP   optional path: also save 128 KB of WRAM at the last frame
-- Needs Lua I/O access, which mesen_check.ps1 enables in its private Mesen copy.
local out = os.getenv("MESEN_SHOT") or "build/mesen_shot.png"
local frames = {}
for n in string.gmatch(os.getenv("MESEN_FRAMES") or "60", "%d+") do
  frames[#frames + 1] = tonumber(n)
end
local multi = #frames > 1
local last = frames[#frames]
local wanted = {}
for _, n in ipairs(frames) do wanted[n] = true end

local count = 0
emu.addEventCallback(function()
  count = count + 1
  if wanted[count] then
    local path = out
    if multi then path = string.gsub(out, "%.png$", "_" .. count .. ".png") end
    local f = io and io.open(path, "wb")
    if not f then emu.stop(2) return end
    f:write(emu.takeScreenshot())
    f:close()
  end
  if count == last then
    local dump = os.getenv("MESEN_DUMP")
    if dump then
      local f = io.open(dump, "wb")
      local chunk = {}
      for a = 0, 0x1FFFF do
        chunk[#chunk + 1] = string.char(emu.read(a, emu.memType.snesWorkRam))
        if #chunk == 4096 then f:write(table.concat(chunk)) chunk = {} end
      end
      f:write(table.concat(chunk))
      f:close()
      -- video RAM (64 KB) and palette RAM (512 bytes) next to the dump
      for _, m in ipairs({{".vram", emu.memType.snesVideoRam, 0xFFFF}, {".cgram", emu.memType.snesCgRam, 0x1FF}}) do
        local g = io.open(dump .. m[1], "wb")
        local part = {}
        for a = 0, m[3] do
          part[#part + 1] = string.char(emu.read(a, m[2]))
          if #part == 4096 then g:write(table.concat(part)) part = {} end
        end
        g:write(table.concat(part))
        g:close()
      end
      -- CPU registers next to the dump, one "key=value" per line
      local s = emu.getState()
      local t = io.open(dump .. ".state.txt", "w")
      for k, v in pairs(s) do
        if string.sub(k, 1, 4) == "cpu." or string.sub(k, 1, 4) == "ppu." then
          t:write(k .. "=" .. tostring(v) .. "\n")
        end
      end
      t:close()
    end
    emu.stop(0)
  end
end, emu.eventType.endFrame)
