# Build the game:      make
# Regenerate data:     make data
# Verify puzzle data:  make check
NASM ?= nasm

SUDOKU.COM: src/sudoku.asm src/font.inc src/puzzles.inc
	$(NASM) -f bin -i src/ src/sudoku.asm -o SUDOKU.COM -l sudoku.lst

data:
	python3 tools/gen_font.py
	python3 tools/gen_puzzles.py
	python3 tools/check_puzzles.py

check:
	python3 tools/check_puzzles.py

run: SUDOKU.COM
	dosbox SUDOKU.COM

clean:
	rm -f SUDOKU.COM sudoku.lst

.PHONY: data check run clean
