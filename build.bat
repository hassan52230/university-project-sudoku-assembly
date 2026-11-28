@echo off
rem Build SUDOKU.COM on Windows (needs nasm.exe in PATH)
nasm -f bin -i src\ src\sudoku.asm -o SUDOKU.COM -l sudoku.lst
if errorlevel 1 goto end
echo Built SUDOKU.COM - run it in DOSBox.
:end
