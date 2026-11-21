@echo off
rem Build the SNES ROM: rebuild and verify the VIC-20 game, generate tables,
rem assemble the bank $7E runtime, assemble the ROM, fix the header checksum.
setlocal
cd /d "%~dp0"
call "%~dp0build.bat" || exit /b 1
if exist build\cheese_and_onion.sfc del build\cheese_and_onion.sfc
if exist build\runtime.bin del build\runtime.bin
python -I tools\vic2snes.py || exit /b 1
python -I tools\spc_build.py || exit /b 1
pushd snes
"%~dp0acme.exe" -f plain -o "%~dp0build\runtime.bin" runtime.asm
popd
if not exist build\runtime.bin (echo RUNTIME ASSEMBLY FAILED & exit /b 1)
pushd snes
"%~dp0acme.exe" -f plain -o "%~dp0build\cheese_and_onion.sfc" main.asm
popd
if not exist build\cheese_and_onion.sfc (echo ASSEMBLY FAILED & exit /b 1)
python -I tools\snes_checksum.py build\cheese_and_onion.sfc || exit /b 1
