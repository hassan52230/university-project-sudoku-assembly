"""Check src/puzzles.inc before building: catches hand edits or a broken generator.

For every puzzle it verifies that:
  - the puzzle and solution are 81 digits each, between 0 and 9 (solution: 1 to 9)
  - the solution is a valid Sudoku (every row, column and 3x3 box has 1-9 once)
  - every given clue matches the solution
  - the puzzle has exactly one solution, and that solution is the stored one
  - the clue count matches its level (EASY 40, MEDIUM 32, HARD 26)
  - the number of puzzles matches PUZZLES_PER_LEVEL, which the game uses to pick one

    python3 tools/check_puzzles.py          # exit code 0 = all good, 1 = problems found
"""

import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from gen_puzzles import LEVELS, OUT, count_solutions, is_valid_solution  # noqa: E402

HEADER = re.compile(r"^;\s*(\w+)\s+#(\d+)\s+\((\d+)\s+clues\)")
DB = re.compile(r"^\s*db\s+([\d,\s]+)$")
PER_LEVEL = re.compile(r"^PUZZLES_PER_LEVEL\s+equ\s+(\d+)", re.MULTILINE)


def parse(text):
    """Returns (puzzles_per_level, [(label, level, declared_clues, digits)]) from puzzles.inc."""
    match = PER_LEVEL.search(text)
    per_level = int(match.group(1)) if match else None
    entries, current = [], None
    for line in text.splitlines():
        header = HEADER.match(line)
        if header:
            level, number, clues = header.group(1), header.group(2), int(header.group(3))
            current = (f"{level} #{number}", level, clues, [])
            entries.append(current)
            continue
        row = DB.match(line)
        if row and current:
            current[3].extend(int(v) for v in row.group(1).replace(" ", "").split(",") if v)
    return per_level, entries


def solve(grid):
    """The unique solution of a puzzle (assumes count_solutions(grid) == 1)."""
    from gen_puzzles import candidates

    grid = grid[:]

    def fill():
        empty = [i for i in range(81) if grid[i] == 0]
        if not empty:
            return True
        i = min(empty, key=lambda k: len(candidates(grid, k)))
        for d in candidates(grid, i):
            grid[i] = d
            if fill():
                return True
        grid[i] = 0
        return False

    return grid if fill() else None


def check(text):
    """Returns a list of problems; empty means every puzzle is fine."""
    problems = []
    per_level, entries = parse(text)
    expected_clues = dict(LEVELS)

    if per_level is None:
        problems.append("PUZZLES_PER_LEVEL is missing")
    for level in expected_clues:
        count = sum(1 for e in entries if e[1] == level)
        if per_level is not None and count != per_level:
            problems.append(f"{level}: {count} puzzles, but PUZZLES_PER_LEVEL is {per_level}")
    order = [e[1] for e in entries]
    if order != sorted(order, key=list(expected_clues).index):
        problems.append("levels must be in the order " + ", ".join(expected_clues) + " (the game indexes by level)")

    for label, level, declared, digits in entries:
        def bad(msg):
            problems.append(f"{label}: {msg}")

        if len(digits) != 162:
            bad(f"expected 162 numbers (puzzle + solution), found {len(digits)}")
            continue
        puzzle, solution = digits[:81], digits[81:]
        if any(not 0 <= v <= 9 for v in puzzle) or any(not 1 <= v <= 9 for v in solution):
            bad("digits out of range")
            continue
        clues = sum(1 for v in puzzle if v)
        if level not in expected_clues:
            bad(f"unknown level {level}")
        elif clues != expected_clues[level] or clues != declared:
            bad(f"{clues} clues, expected {expected_clues[level]} (comment says {declared})")
        if not is_valid_solution(solution):
            bad("stored solution breaks the Sudoku rules")
            continue
        if any(p not in (0, s) for p, s in zip(puzzle, solution)):
            bad("a given clue doesn't match the solution")
            continue
        found = count_solutions(puzzle)
        if found != 1:
            bad("has no solution" if found == 0 else "has more than one solution")
        elif solve(puzzle) != solution:
            bad("its only solution differs from the stored one")
    return problems, len(entries)


def main():
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else OUT
    problems, count = check(path.read_text())
    if problems:
        print(f"{path}: {len(problems)} problem(s)")
        for p in problems:
            print(f"  - {p}")
        return 1
    print(f"{path}: all {count} puzzles OK (valid, unique solution, correct clue counts)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
