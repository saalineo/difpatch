from difpatch.api import (
    apply_patch,
    apply_patch_bytes,
    diff_lines,
    unified_diff,
    unified_diff_bytes,
)
from support.prng import Prng, copy_lines, join_lines, mutate, random_lines


def _byte_line(mut rng: Prng) -> List[Byte]:
    var choice = rng.bounded(6)
    if choice == 0:
        return [0xFF, 0x80]
    if choice == 1:
        return [0x00, 0xC3, 0x28]
    if choice == 2:
        return [0xE9, 0x0D]
    if choice == 3:
        var s = String("--- a/f.txt").as_bytes()
        var b = List[Byte](capacity=len(s))
        b.extend(s)
        return b^
    if choice == 4:
        return []
    return [0x61, 0x62]


def _join_byte_lines(lines: List[List[Byte]], trailing_nl: Bool) -> List[Byte]:
    var out = List[Byte]()
    for i in range(len(lines)):
        out.extend(Span(lines[i]))
        if i + 1 < len(lines) or trailing_nl:
            out.append(10)
    return out^


def expect_bytes_round_trip(seed: UInt64, old: List[Byte], new: List[Byte]) raises:
    var patch = unified_diff_bytes(Span(old), Span(new))
    var rebuilt = apply_patch_bytes(Span(old), Span(patch))
    if len(rebuilt) != len(new):
        raise Error("bytes round-trip seed " + String(seed) + ": length differs")
    for i in range(len(rebuilt)):
        if rebuilt[i] != new[i]:
            raise Error("bytes round-trip seed " + String(seed) + ": byte differs")


def expect_round_trip(seed: UInt64, old: String, new: String) raises:
    try:
        var raw = diff_lines(old, new, compact=False)
        var compacted = diff_lines(old, new, compact=True)
        raw.validate()
        compacted.validate()
        if compacted.edit_distance() != raw.edit_distance():
            raise Error("compaction changed edit distance")
        var patch = unified_diff(old, new)
        var rebuilt = apply_patch(old, patch)
        if rebuilt != new:
            raise Error("round-trip seed " + String(seed) + ": patch result differs")
    except e:
        raise Error("round-trip seed " + String(seed) + ": " + String(e))


def main() raises:
    expect_round_trip(0, "", "")
    expect_round_trip(1, "", "one\n")
    expect_round_trip(2, "one\n", "")
    expect_round_trip(3, "same\n", "same\n")
    expect_round_trip(4, "old\n", "new\n")
    expect_round_trip(5, "one", "one\n")
    expect_round_trip(6, "one\n", "one")

    for seed in range(64):
        var rng = Prng(UInt64(seed))
        var old_lines = random_lines(rng)
        var edit_count = rng.bounded(8)
        var new_lines = mutate(rng, copy_lines(old_lines), edit_count)
        var old = join_lines(old_lines, rng.bounded(2) == 0)
        var new = join_lines(new_lines, rng.bounded(2) == 0)
        expect_round_trip(UInt64(seed), old, new)

    for seed in range(64):
        var rng = Prng(UInt64(seed) + 9000)
        var old_lines = List[List[Byte]]()
        for _ in range(rng.bounded(12)):
            old_lines.append(_byte_line(rng))
        var new_lines = List[List[Byte]]()
        for i in range(len(old_lines)):
            new_lines.append(old_lines[i].copy())
        for _ in range(rng.bounded(6)):
            var act = rng.bounded(3)
            if act == 0 or len(new_lines) == 0:
                new_lines.insert(rng.bounded(len(new_lines) + 1), _byte_line(rng))
            elif act == 1:
                _ = new_lines.pop(rng.bounded(len(new_lines)))
            else:
                new_lines[rng.bounded(len(new_lines))] = _byte_line(rng)
        var old_bytes = _join_byte_lines(old_lines, rng.bounded(2) == 0)
        var new_bytes = _join_byte_lines(new_lines, rng.bounded(2) == 0)
        expect_bytes_round_trip(UInt64(seed), old_bytes, new_bytes)
