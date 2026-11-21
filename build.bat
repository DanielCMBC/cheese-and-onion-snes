@echo off
rem Rebuild the VIC-20 game from src\ and check it against the original blocks.
setlocal
cd /d "%~dp0"
if not exist build mkdir build
set FAIL=0
for %%B in (2000 4000 6000 a000) do (
  if exist build\%%B.prg del build\%%B.prg
  pushd src
  "%~dp0acme.exe" -f plain -o "%~dp0build\%%B.prg" %%B.asm
  popd
  if not exist build\%%B.prg (
    echo %%B.prg  FAILED TO ASSEMBLE
    set FAIL=1
  ) else (
    fc /b build\%%B.prg %%B.prg >nul && (echo %%B.prg  identical to original) || (echo %%B.prg  DIFFERS from original & set FAIL=1)
  )
)
if "%FAIL%"=="1" (echo BUILD OR VERIFY FAILED & exit /b 1)

rem Pack the rebuilt blocks onto a fresh disk image for VICE.
set C1541=GTK3VICE-3.8-win64\GTK3VICE-3.8-win64\bin\c1541.exe
"%C1541%" -format "onion,2a" d64 build\cheese_and_onion_rebuilt.d64 ^
  -write loader.prg.prg loader.prg -write build\2000.prg 2000 -write build\4000.prg 4000 ^
  -write build\6000.prg 6000 -write build\a000.prg a000 >nul
echo Wrote build\cheese_and_onion_rebuilt.d64
