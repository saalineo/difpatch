from difpatch.api import (
    apply_patch,
    apply_patch_bytes,
    diff_lines,
    myers_diff,
    unified_diff,
    unified_diff_bytes,
)
from difpatch.apply import ApplyOptions, apply_report
from difpatch.format import format_patch, format_patch_bytes
from difpatch.hunks import group_hunks
from difpatch.parse import parse_patch, reverse_patch
from difpatch.tokenize import LineSplitter, tokenize_pair
from support.prng import Prng, copy_lines, join_lines, mutate, random_lines


def expect_bytes_eq(name: String, got: List[Byte], want: List[Byte]) raises:
    if len(got) != len(want):
        raise Error(name + ": length " + String(len(got)) + " != " + String(len(want)))
    for i in range(len(got)):
        if got[i] != want[i]:
            raise Error(name + ": byte mismatch at " + String(i))


def expect_eq(name: String, got: String, want: String) raises:
    if got != want:
        raise Error(name + ": got\n" + got + "\nwant\n" + want)


def expect_fails(name: String, original: String, patch: String, needle: String, max_offset: Int = 0, max_fuzz: Int = 0) raises:
    try:
        _ = apply_patch(original, patch, max_offset, max_fuzz)
    except e:
        if needle not in String(e):
            raise Error(name + ": wrong error: " + String(e))
        return
    raise Error(name + ": expected failure")


def expect_invalid_labels(name: String, old_label: String, new_label: String) raises:
    try:
        _ = unified_diff("a\n", "b\n", 3, old_label, new_label)
    except e:
        if "line breaks" not in String(e):
            raise Error(name + ": wrong error: " + String(e))
        return
    raise Error(name + ": expected failure")


def count_hunks(patch: String) -> Int:
    var n = 0
    for line in patch.splitlines():
        if line.startswith("@@"):
            n += 1
    return n


def numbered(count: Int, changed: List[Int]) -> String:
    var s = String()
    for i in range(1, count + 1):
        s += ("X" if i in changed else "L") + String(i) + "\n"
    return s


def main() raises:
    # Public API surface.
    var dl = diff_lines("a\nb\n", "a\nc\n")
    if dl.edit_distance() != 2 or dl.old_len != 2 or dl.new_len != 2:
        raise Error("diff_lines")
    var ia: List[UInt32] = [1, 2, 3]
    var ib: List[UInt32] = [1, 3]
    if myers_diff(Span(ia), Span(ib)).edit_distance() != 1:
        raise Error("myers_diff")

    # Formatter quirks.
    expect_eq("replace", unified_diff("a\nb\nc\n", "a\nB\nc\n"), "--- a/f.txt\n+++ b/f.txt\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n")
    expect_eq("identical", unified_diff("a\n", "a\n"), "")
    expect_eq("into empty", unified_diff("", "x\n"), "--- a/f.txt\n+++ b/f.txt\n@@ -0,0 +1 @@\n+x\n")
    expect_eq("to empty", unified_diff("x\n", ""), "--- a/f.txt\n+++ b/f.txt\n@@ -1 +0,0 @@\n-x\n")
    expect_eq("no eol", unified_diff("one", "one\n"), "--- a/f.txt\n+++ b/f.txt\n@@ -1 +1 @@\n-one\n\\ No newline at end of file\n+one\n")
    expect_eq("ctx0 insert", unified_diff("a\nb\n", "a\nx\nb\n", 0), "--- a/f.txt\n+++ b/f.txt\n@@ -1,0 +2 @@\n+x\n")
    expect_invalid_labels("old label newline", "bad\nlabel", "b/f.txt")
    expect_invalid_labels("new label carriage return", "a/f.txt", "bad\rlabel")

    # Grouping: gap of 6 lines merges at context 3, a gap of 7 splits.
    var old = numbered(10, List[Int]())
    expect_eq("merge", String(count_hunks(unified_diff(old, numbered(10, [2, 9])))), "1")
    expect_eq("split", String(count_hunks(unified_diff(numbered(11, List[Int]()), numbered(11, [2, 10])))), "2")

    # Parser tolerance: git preamble, timestamps, omitted counts, section heading, stripped blank context.
    expect_eq("git style", apply_patch("a\n\n\n", "diff --git a/f b/f\nindex 1..2 100644\n--- a/f\t2020-01-01\n+++ b/f\t2020-01-02\n@@ -1,3 +1,3 @@ def f():\n a\n-\n+B\n\n"), "a\nB\n\n")
    expect_eq("blank patch", apply_patch("keep\n", ""), "keep\n")
    # Content lines that look like headers must stay content.
    var tricky = "a\n--- x\n+++ y\n"
    expect_eq("tricky", apply_patch(tricky, unified_diff(tricky, "a\n--- x\n+++ z\n")), "a\n--- x\n+++ z\n")
    expect_fails("truncated", "a\n", "--- a\n+++ b\n@@ -1,2 +1,2 @@\n a\n", "truncated")
    expect_fails("two files", "a\n", "--- a\n+++ b\n@@ -1 +1 @@\n-a\n+b\n--- c\n+++ d\n", "multiple files")
    expect_fails("overlong", "a\n", "--- a\n+++ b\n@@ -1 +1 @@\n-a\n+b\n+c\n", "more lines")
    expect_fails("overlong deletion prefix", "a\n", "--- a\n+++ b\n@@ -1 +1 @@\n-a\n+b\n--extra\n", "more lines")
    expect_fails("overlong insertion prefix", "a\n", "--- a\n+++ b\n@@ -1 +1 @@\n-a\n+b\n+++extra\n", "more lines")

    # A damaged later header must fail, never silently drop its hunk.
    var first = String("--- a\n+++ b\n@@ -1 +1 @@\n-a\n+A\n")
    for header in ["@@-3 +3 @@", "@ -3 +3 @@", "x@@ -3 +3 @@"]:
        expect_fails("damaged " + header, "a\nb\nc\n", first + header + "\n-c\n+C\n", "unexpected text")
    expect_fails("damaged only header", "a\n", "--- a\n+++ b\n@@-1 +1 @@\n-a\n+A\n", "unexpected text")
    expect_eq("trailing blank lines", apply_patch("a\n", first + "\n \t\r\n"), "A\n")
    # Start 0 is only legal for an empty range; it used to index line -1 and abort.
    expect_fails("old start 0", "a\n", "--- a\n+++ b\n@@ -0,1 +1 @@\n-z\n+A\n", "malformed hunk header")
    expect_fails("new start 0", "a\n", "--- a\n+++ b\n@@ -1 +0 @@\n-a\n+A\n", "malformed hunk header")

    # The git format-patch signature (version or custom text) is not hunk content; structural trailers still fail.
    expect_eq("signature", apply_patch("a\n", first + "-- \n2.50.0\n\n"), "A\n")
    expect_eq("signature crlf", apply_patch("a\n", first + "-- \r\n2.50.0\r\n"), "A\n")
    expect_eq("custom signature", apply_patch("a\n", first + "-- \nnot a version\n"), "A\n")
    expect_eq("multiline custom signature", apply_patch("a\n", first + "-- \nGenerated by\nMy Tool v1\n"), "A\n")
    expect_fails("empty signature", "a\n", first + "-- \n   \n", "more lines")
    expect_fails("hunk after signature", "a\n", first + "-- \n2.50.0\n@@ -3 +3 @@\n-c\n+C\n", "more lines")
    expect_fails("hunk after custom signature", "a\n", first + "-- \ncustom sig\n@@ -3 +3 @@\n-c\n+C\n", "more lines")
    expect_fails("file after signature", "a\n", first + "-- \ncustom sig\n--- a\n+++ b\n", "more lines")
    expect_fails("diff header after signature", "a\n", first + "-- \ncustom sig\ndiff --git a/x b/x\n", "more lines")
    expect_fails("negative offset", "a\n", first, "must be >= 0", -1)
    expect_fails("negative fuzz", "a\n", first, "must be >= 0", 0, -1)

    # Strict patcher: error names the hunk; drift needs an explicit offset budget.
    var base = numbered(12, List[Int]())
    var patch = unified_diff(base, numbered(12, [6]))
    var drifted = "new1\nnew2\n" + base
    expect_fails("drift strict", drifted, patch, "hunk 1")
    expect_eq("drift offset", apply_patch(drifted, patch, 5), "new1\nnew2\n" + numbered(12, [6]))
    expect_fails("offset too small", drifted, patch, "hunk 1", 1)
    expect_eq("huge offset", apply_patch("a\n", "--- a\n+++ b\n@@ -2000000000 +2000000000 @@\n-a\n+b\n", 2_000_000_000), "b\n")
    var report = apply_report(drifted.as_bytes(), patch.as_bytes(), parse_patch(patch.as_bytes()), ApplyOptions(5, 0))
    if report.results[0].offset != 2:
        raise Error("report offset")
    # Ambiguity is refused, not guessed.
    expect_fails("ambiguous", "z\nz\nz\n", "--- a\n+++ b\n@@ -2 +2 @@\n-q\n+r\n", "does not match")
    expect_fails("tie", "q\nx\nq\n", "--- a\n+++ b\n@@ -2 +2 @@\n-q\n+r\n", "more than one place", 1)
    # Fuzz may drop context, never removed lines.
    expect_eq("fuzz ctx", apply_patch("q\nb\nc\n", "--- a\n+++ b\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n", 0, 1), "q\nB\nc\n")
    expect_fails("fuzz removed", "a\nXX\nc\n", "--- a\n+++ b\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n", "hunk 1", 0, 2)
    # Applying twice must fail.
    var once = apply_patch(base, patch)
    expect_fails("twice", once, patch, "hunk 1")
    # A good hunk survives a bad neighbour in the report.
    var two = unified_diff(numbered(30, List[Int]()), numbered(30, [2, 28]))
    var broken = numbered(30, List[Int]()).replace("L28", "ZZ")
    var rep2 = apply_report(broken.as_bytes(), two.as_bytes(), parse_patch(two.as_bytes()), ApplyOptions())
    if not rep2.results[0].applied or rep2.results[1].applied:
        raise Error("partial report wrong")

    # Cumulative drift tracking: hunk 1 shifts +3, hunk 2 shifts +5 (+2 beyond hunk 1).
    # With max_offset=3, hunk 2 fails without track_drift and succeeds with track_drift=True.
    var drift_base = numbered(30, List[Int]())
    var drift_patch = unified_diff(drift_base, numbered(30, [3, 25]))
    var drift_input = "p1\np2\np3\n" + numbered(12, List[Int]()) + "m1\nm2\n"
    for i in range(13, 31):
        drift_input += "L" + String(i) + "\n"
    var parsed_drift = parse_patch(drift_patch.as_bytes())
    var rep_no_track = apply_report(drift_input.as_bytes(), drift_patch.as_bytes(), parsed_drift, ApplyOptions(3, 0, False))
    if not rep_no_track.results[0].applied or rep_no_track.results[0].offset != 3 or rep_no_track.results[1].applied:
        raise Error("expected hunk 1 to apply (+3) and hunk 2 to fail without track_drift")
    var rep_track = apply_report(drift_input.as_bytes(), drift_patch.as_bytes(), parsed_drift, ApplyOptions(3, 0, True))
    if not rep_track.results[0].applied or rep_track.results[0].offset != 3:
        raise Error("track_drift hunk 1 wrong")
    if not rep_track.results[1].applied or rep_track.results[1].offset != 5:
        raise Error("track_drift hunk 2 wrong")
    var drift_expected = "p1\np2\np3\n" + numbered(12, [3]) + "m1\nm2\n"
    for i in range(13, 31):
        drift_expected += ("X" if i == 25 else "L") + String(i) + "\n"
    expect_eq("track_drift output", String(from_utf8=rep_track^.take_output()), drift_expected)

    # Round trip over contexts and trailing-newline variants; plus the drift safety property.
    for seed in range(200):
        var rng = Prng(UInt64(seed) + 1000)
        var old_lines = random_lines(rng)
        var new_lines = mutate(rng, copy_lines(old_lines), rng.bounded(8))
        var o = join_lines(old_lines, rng.bounded(2) == 0)
        var n = join_lines(new_lines, rng.bounded(2) == 0)
        var ctx = rng.bounded(6)
        var p = unified_diff(o, n, ctx)
        expect_eq("roundtrip " + String(seed), apply_patch(o, p), n)
    # Drift with unique lines: always lands on the right spot (zero-context pure inserts are positional only).
    for seed in range(100):
        var rng = Prng(UInt64(seed) + 5000)
        var count = 5 + rng.bounded(20)
        var changed = List[Int]()
        for _ in range(1 + rng.bounded(3)):
            changed.append(1 + rng.bounded(count))
        var p = unified_diff(numbered(count, List[Int]()), numbered(count, changed), 1 + rng.bounded(4))
        var extra = 1 + rng.bounded(6)
        var lead = String()
        for i in range(extra):
            lead += "drift" + String(i) + "\n"
        expect_eq("drift " + String(seed), apply_patch(lead + numbered(count, List[Int]()), p, 10), lead + numbered(count, changed))

    # Byte-level API: arbitrary non-UTF-8 bytes (0x00, 0x80, 0xC3, 0xFF, \r, no-eol).
    var raw_old: List[Byte] = [
        0xFF, 0x0A,
        0x00, 0x80, 0x0D, 0x0A,
        0xC3, 0x28, 0x0A,
        0xE9,
    ]
    var raw_new: List[Byte] = [
        0xFF, 0x0A,
        0x00, 0x81, 0x0A,
        0xC3, 0x28, 0x0A,
        0xE9, 0x0A,
    ]
    var raw_same = raw_old.copy()
    expect_bytes_eq("bytes identical", unified_diff_bytes(Span(raw_old), Span(raw_same)), List[Byte]())
    var raw_patch = unified_diff_bytes(Span(raw_old), Span(raw_new))
    expect_bytes_eq("bytes roundtrip", apply_patch_bytes(Span(raw_old), Span(raw_patch)), raw_new)
    expect_bytes_eq("bytes ctx0", apply_patch_bytes(Span(raw_old), Span(unified_diff_bytes(Span(raw_old), Span(raw_new), 0))), raw_new)

    # format_patch_bytes succeeds on non-UTF-8; format_patch still validates UTF-8.
    var raw_pair = tokenize_pair(Span(raw_old), Span(raw_new), LineSplitter())
    var raw_diff = myers_diff(Span(raw_pair.old.ids), Span(raw_pair.new.ids))
    var raw_hunks = group_hunks(raw_diff.ops, 3)
    var fmt_bytes = format_patch_bytes(raw_hunks, Span(raw_old), raw_pair.old.spans, Span(raw_new), raw_pair.new.spans, "a/bin", "b/bin")
    expect_bytes_eq("format_patch_bytes", fmt_bytes, unified_diff_bytes(Span(raw_old), Span(raw_new), 3, "a/bin", "b/bin"))
    var format_threw = False
    try:
        _ = format_patch(raw_hunks, Span(raw_old), raw_pair.old.spans, Span(raw_new), raw_pair.new.spans, "a/bin", "b/bin")
    except:
        format_threw = True
    if not format_threw:
        raise Error("format_patch should reject invalid UTF-8")

    # Non-UTF-8 mismatch error stays clean (lossy display, no UTF-8 decode crash).
    var mismatched: List[Byte] = [0xFE, 0x0A, 0x00, 0x80, 0x0D, 0x0A]
    var bad_byte_threw = False
    try:
        _ = apply_patch_bytes(Span(mismatched), Span(raw_patch))
    except e:
        if "does not match" not in String(e):
            raise Error("bytes mismatch wrong error: " + String(e))
        bad_byte_threw = True
    if not bad_byte_threw:
        raise Error("expected bytes mismatch failure")

    # Reverse patching: text, non-UTF-8 bytes, no-EOL, empty/add/delete, blank, double-reverse, and metadata.
    var rev_old = "a\nb\nc\n"
    var rev_new = "a\nB\nC\nc\n"
    var rev_patch = unified_diff(rev_old, rev_new, old_label="a/orig", new_label="b/mod")
    expect_eq("reverse text", apply_patch(rev_new, rev_patch, reverse=True), rev_old)
    expect_bytes_eq("reverse bytes non-utf8", apply_patch_bytes(Span(raw_new), Span(raw_patch), reverse=True), raw_old)
    var parsed_fwd = parse_patch(rev_patch.as_bytes())
    var parsed_rev = reverse_patch(parsed_fwd^)
    if parsed_rev.old_label != "b/mod" or parsed_rev.new_label != "a/orig":
        raise Error("reverse_patch did not swap labels")
    if parsed_rev.hunks[0].old_count != 4 or parsed_rev.hunks[0].new_count != 3:
        raise Error("reverse_patch did not swap hunk counts")
    if parsed_rev.inserted_bytes != 2:  # "b\n"
        raise Error("reverse_patch inserted_bytes mismatch: " + String(parsed_rev.inserted_bytes))
    var parsed_dbl = reverse_patch(parsed_rev^)
    if parsed_dbl.old_label != "a/orig" or parsed_dbl.new_label != "b/mod":
        raise Error("double reverse_patch did not restore labels")
    expect_eq("reverse add file", apply_patch("x\ny\n", unified_diff("", "x\ny\n"), reverse=True), "")
    expect_eq("reverse delete file", apply_patch("", unified_diff("x\ny\n", ""), reverse=True), "x\ny\n")
    expect_eq("reverse blank patch", apply_patch("keep\n", "", reverse=True), "keep\n")
    var noeol_old = "a\nb"
    var noeol_new = "a\nB\n"
    expect_eq("reverse no_eol", apply_patch(noeol_new, unified_diff(noeol_old, noeol_new), reverse=True), noeol_old)
    var rev_drifted = "hdr\n" + rev_new
    expect_eq("reverse with offset", apply_patch(rev_drifted, rev_patch, max_offset=5, reverse=True), "hdr\n" + rev_old)

    print("patch: PASS")
