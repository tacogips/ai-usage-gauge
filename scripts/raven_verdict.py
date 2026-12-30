"""Match the expected evidence of an exhaustive baseline and an initial-state mutant."""
import re


def verdict_lines(output):
    return re.findall(r"^(?:holds|violated)\b[^\n]*", output, re.MULTILINE)


def holds(output, invariant):
    lines = verdict_lines(output)
    return (len(lines) == 1
            and lines[0] == output.strip().splitlines()[-1]
            and not re.search(r"^(?:Error:|error:|raven: no verdict:|\[State\b)", output, re.M)
            and re.fullmatch(rf"holds {re.escape(invariant)}: veil, [1-9]\d* states", lines[0]) is not None)


def violates_initial(output, invariant, *fields):
    lines = verdict_lines(output)
    if (len(lines) != 1 or
            not re.fullmatch(rf"violated {re.escape(invariant)}: (?:simulator, 1 state, seed \d+|veil, 1 state)", lines[0])):
        return False
    headers = list(re.finditer(r"^\[State \d+\]$", output, re.MULTILINE))
    if len(headers) != 1 or headers[0][0] != "[State 0]":
        return False
    state, separator, _ = output[headers[0].end():].partition(lines[0])
    return bool(separator) and all(field in state for field in fields)
