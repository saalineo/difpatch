from difpatch.api import (
    apply_patch,
    diff_lines,
    histogram_diff,
    merge,
    patience_diff,
    unified_diff,
)
from difpatch.merge import MergeOptions
from difpatch.types import DiffAlgorithm, DiffResult
from support.oracle import reconstruct
from support.prng import Prng, copy_lines, join_lines, mutate, random_lines


def strs(ids: List[UInt32]) -> List[String]:
    var out = List[String]()
    for id in ids:
        out.append(String(id))
    return out^


def ids(*values: Int) -> List[UInt32]:
    var out = List[UInt32]()
    for v in values:
        out.append(UInt32(v))
    return out^


def check_token_diff(old: List[UInt32], new: List[UInt32], max_cost: UInt32 = 0) raises:
    var p_res = patience_diff(Span(old), Span(new), max_cost)
    p_res.validate()
    if reconstruct(strs(old), strs(new), p_res.ops) != strs(new):
        raise Error("patience_diff: reconstruct differs from new")

    var h_res = histogram_diff(Span(old), Span(new), max_cost)
    h_res.validate()
    if reconstruct(strs(old), strs(new), h_res.ops) != strs(new):
        raise Error("histogram_diff: reconstruct differs from new")


def main() raises:
    # 1. Edge cases.
    check_token_diff(ids(), ids())
    check_token_diff(ids(), ids(1, 2, 3))
    check_token_diff(ids(1, 2, 3), ids())
    check_token_diff(ids(1, 2, 3), ids(1, 2, 3))
    check_token_diff(ids(1, 2, 3), ids(4, 5, 6))
    check_token_diff(ids(4000000000, 1, 4294967295), ids(2, 4000000000, 3))

    # 2. Structural alignment: unique function header anchors even when boilerplate repeats.
    var old_code = (
        "fn a() {\n"
        "    let x = 0\n"
        "    return x\n"
        "}\n"
        "fn b() {\n"
        "    let x = 0\n"
        "    return x\n"
        "}\n"
    )
    var new_code = (
        "fn b() {\n"
        "    let x = 0\n"
        "    return x\n"
        "}\n"
        "fn c() {\n"
        "    let y = 1\n"
        "    return y\n"
        "}\n"
    )
    var p_patch = unified_diff(old_code, new_code, algorithm=DiffAlgorithm.PATIENCE)
    var h_patch = unified_diff(old_code, new_code, algorithm=DiffAlgorithm.HISTOGRAM)
    if apply_patch(old_code, p_patch) != new_code:
        raise Error("patience structural round-trip failed")
    if apply_patch(old_code, h_patch) != new_code:
        raise Error("histogram structural round-trip failed")
    # Patience anchors on unique `fn b() {` rather than matching the shared body of `fn a()` with `fn c()`.
    if "-fn b() {" in p_patch or "+fn b() {" in p_patch:
        raise Error("patience should keep unique fn b() anchored:\n" + p_patch)

    # 3. Repetitive corpus with zero unique lines (exercises histogram run expansion).
    var rng = Prng(42)
    var rep_old = List[UInt32]()
    var rep_new = List[UInt32]()
    for i in range(600):
        var v = UInt32(rng.bounded(12))
        rep_old.append(v)
        if i % 15 == 0:
            rep_new.append(UInt32(rng.bounded(12)))
        else:
            rep_new.append(v)
    check_token_diff(rep_old, rep_new)
    check_token_diff(rep_old, rep_new, max_cost=50)

    # 4. High-level diff_lines & merge with PATIENCE / HISTOGRAM.
    var d_pat = diff_lines(old_code, new_code, algorithm=DiffAlgorithm.PATIENCE)
    var d_hist = diff_lines(old_code, new_code, algorithm=DiffAlgorithm.HISTOGRAM)
    d_pat.validate()
    d_hist.validate()

    var m_hist = merge(
        "a\nb\nc\n",
        "a\nB\nc\n",
        "a\nb\nC\n",
        MergeOptions(algorithm=DiffAlgorithm.HISTOGRAM),
    )
    if m_hist.has_conflicts():
        raise Error("histogram merge should not conflict")
    if String(from_utf8=m_hist.output) != "a\nB\nC\n":
        raise Error("histogram merge output mismatch")

    # 5. Randomized token + line round-trip fuzzing.
    for seed in range(100):
        var r = Prng(UInt64(seed) + 500)
        var old_lines = random_lines(r)
        var new_lines = mutate(r, copy_lines(old_lines), r.bounded(8))
        var o = join_lines(old_lines, r.bounded(2) == 0)
        var n = join_lines(new_lines, r.bounded(2) == 0)
        var pat_p = unified_diff(o, n, algorithm=DiffAlgorithm.PATIENCE)
        var hist_p = unified_diff(o, n, algorithm=DiffAlgorithm.HISTOGRAM)
        if apply_patch(o, pat_p) != n:
            raise Error("patience fuzz round-trip failed at seed " + String(seed))
        if apply_patch(o, hist_p) != n:
            raise Error("histogram fuzz round-trip failed at seed " + String(seed))

    print("patience: PASS")
