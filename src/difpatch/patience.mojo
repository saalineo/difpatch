from std.collections import Dict

from difpatch.myers import _Builder, diff_ids
from difpatch.simd import common_prefix, common_suffix
from difpatch.types import DiffResult, OpTag


comptime _MIN_ANCHOR_SIZE = 3
comptime _MAX_HISTOGRAM_PAIRS = 250_000


@fieldwise_init
struct _Anchor(ImplicitlyCopyable):
    var a_pos: Int
    var b_pos: Int


def _emit_myers(
    a: Span[UInt32, _],
    b: Span[UInt32, _],
    a_lo: Int,
    a_hi: Int,
    b_lo: Int,
    b_hi: Int,
    max_cost: UInt32,
    mut out: _Builder,
) raises:
    var res = diff_ids(a[a_lo:a_hi], b[b_lo:b_hi], max_cost)
    for op in res.ops:
        if op.tag == OpTag.EQUAL:
            out.equal(Int(op.length))
        elif op.tag == OpTag.DELETE:
            out.delete(Int(op.length))
        else:
            out.insert(Int(op.length))


def _lis(matches: List[_Anchor]) -> List[_Anchor]:
    var n = len(matches)
    if n == 0:
        return List[_Anchor]()
    var tails_b = List[Int]()
    var tails_idx = List[Int]()
    var prev = List[Int](length=n, fill=-1)
    for idx in range(n):
        var b_pos = matches[idx].b_pos
        var lo = 0
        var hi = len(tails_b)
        while lo < hi:
            var mid = (lo + hi) // 2
            if tails_b[mid] < b_pos:
                lo = mid + 1
            else:
                hi = mid
        if lo == len(tails_b):
            tails_b.append(b_pos)
            tails_idx.append(idx)
        else:
            tails_b[lo] = b_pos
            tails_idx[lo] = idx
        if lo > 0:
            prev[idx] = tails_idx[lo - 1]
    var rev = List[_Anchor]()
    var cur = tails_idx[len(tails_idx) - 1]
    while cur != -1:
        rev.append(matches[cur])
        cur = prev[cur]
    var out = List[_Anchor](capacity=len(rev))
    for i in range(len(rev) - 1, -1, -1):
        out.append(rev[i])
    return out^


def _best_histogram_run(
    a: Span[UInt32, _],
    b: Span[UInt32, _],
    a_lo: Int,
    a_hi: Int,
    b_lo: Int,
    b_hi: Int,
    tok: UInt32,
) -> Tuple[Int, Int, Int]:
    """Find the longest matching contiguous run containing `tok`, breaking ties toward the midpoint."""
    var occ_a = List[Int]()
    var occ_b = List[Int]()
    for i in range(a_lo, a_hi):
        if a[i] == tok:
            occ_a.append(i)
    for j in range(b_lo, b_hi):
        if b[j] == tok:
            occ_b.append(j)

    var mid_sum_a = a_lo + a_hi
    var mid_sum_b = b_lo + b_hi
    var best_len = 0
    var best_dist = 0
    var best_a = a_lo
    var best_b = b_lo

    for i in occ_a:
        for j in occ_b:
            var lo_a = i
            var lo_b = j
            while lo_a > a_lo and lo_b > b_lo and a[lo_a - 1] == b[lo_b - 1]:
                lo_a -= 1
                lo_b -= 1
            var hi_a = i + 1
            var hi_b = j + 1
            while hi_a < a_hi and hi_b < b_hi and a[hi_a] == b[hi_b]:
                hi_a += 1
                hi_b += 1
            var run_len = hi_a - lo_a
            var dist = abs((lo_a + hi_a) - mid_sum_a) + abs((lo_b + hi_b) - mid_sum_b)
            if run_len > best_len or (run_len == best_len and dist < best_dist):
                best_len = run_len
                best_dist = dist
                best_a = lo_a
                best_b = lo_b
    return (best_a, best_b, best_len)


def _solve_anchored(
    a: Span[UInt32, _],
    b: Span[UInt32, _],
    var a_lo: Int,
    var a_hi: Int,
    var b_lo: Int,
    var b_hi: Int,
    max_cost: UInt32,
    histogram: Bool,
    mut out: _Builder,
) raises:
    var prefix = common_prefix(a[a_lo:a_hi], b[b_lo:b_hi], min(a_hi - a_lo, b_hi - b_lo))
    a_lo += prefix
    b_lo += prefix
    out.equal(prefix)

    var suffix = common_suffix(a[a_lo:a_hi], b[b_lo:b_hi], min(a_hi - a_lo, b_hi - b_lo))
    a_hi -= suffix
    b_hi -= suffix

    var na = a_hi - a_lo
    var nb = b_hi - b_lo
    if na == 0:
        out.insert(nb)
        out.equal(suffix)
        return
    if nb == 0:
        out.delete(na)
        out.equal(suffix)
        return
    if na <= _MIN_ANCHOR_SIZE or nb <= _MIN_ANCHOR_SIZE:
        _emit_myers(a, b, a_lo, a_hi, b_lo, b_hi, max_cost, out)
        out.equal(suffix)
        return

    var top = UInt32(0)
    for i in range(a_lo, a_hi):
        top = max(top, a[i])
    for j in range(b_lo, b_hi):
        top = max(top, b[j])

    var matches = List[_Anchor]()
    var has_common = False
    var has_hist_cand = False
    var best_tok = UInt32(0)
    var best_pairs = _MAX_HISTOGRAM_PAIRS + 1

    if Int(top) < 4 * (na + nb) + 64:
        var size = Int(top) + 1
        var count_a = List[Int](length=size, fill=0)
        var count_b = List[Int](length=size, fill=0)
        var pos_b = List[Int](length=size, fill=0)
        for i in range(a_lo, a_hi):
            count_a[Int(a[i])] += 1
        for j in range(b_lo, b_hi):
            var ti = Int(b[j])
            count_b[ti] += 1
            pos_b[ti] = j
        for i in range(a_lo, a_hi):
            var t = a[i]
            var ti = Int(t)
            var cb = count_b[ti]
            if cb == 0:
                continue
            has_common = True
            var ca = count_a[ti]
            if ca == 1 and cb == 1:
                matches.append(_Anchor(i, pos_b[ti]))
            elif histogram and len(matches) == 0:
                var pairs = ca * cb
                if pairs < best_pairs:
                    best_pairs = pairs
                    best_tok = t
                    has_hist_cand = True
    else:
        var count_a = Dict[UInt32, Int]()
        var count_b = Dict[UInt32, Int]()
        var pos_b = Dict[UInt32, Int]()
        for i in range(a_lo, a_hi):
            var t = a[i]
            count_a[t] = count_a.get(t, 0) + 1
        for j in range(b_lo, b_hi):
            var t = b[j]
            count_b[t] = count_b.get(t, 0) + 1
            pos_b[t] = j
        for i in range(a_lo, a_hi):
            var t = a[i]
            var cb = count_b.get(t, 0)
            if cb == 0:
                continue
            has_common = True
            var ca = count_a.get(t, 0)
            if ca == 1 and cb == 1:
                matches.append(_Anchor(i, pos_b[t]))
            elif histogram and len(matches) == 0:
                var pairs = ca * cb
                if pairs < best_pairs:
                    best_pairs = pairs
                    best_tok = t
                    has_hist_cand = True

    if not has_common:
        out.delete(na)
        out.insert(nb)
        out.equal(suffix)
        return

    if len(matches) > 0:
        var anchors = _lis(matches)
        var cur_a = a_lo
        var cur_b = b_lo
        for anchor in anchors:
            if anchor.a_pos > cur_a or anchor.b_pos > cur_b:
                _solve_anchored(a, b, cur_a, anchor.a_pos, cur_b, anchor.b_pos, max_cost, histogram, out)
            out.equal(1)
            cur_a = anchor.a_pos + 1
            cur_b = anchor.b_pos + 1
        if cur_a < a_hi or cur_b < b_hi:
            _solve_anchored(a, b, cur_a, a_hi, cur_b, b_hi, max_cost, histogram, out)
    elif histogram and has_hist_cand and best_pairs <= _MAX_HISTOGRAM_PAIRS:
        var run = _best_histogram_run(a, b, a_lo, a_hi, b_lo, b_hi, best_tok)
        var run_a = run[0]
        var run_b = run[1]
        var run_len = run[2]
        if run_a > a_lo or run_b > b_lo:
            _solve_anchored(a, b, a_lo, run_a, b_lo, run_b, max_cost, histogram, out)
        out.equal(run_len)
        if run_a + run_len < a_hi or run_b + run_len < b_hi:
            _solve_anchored(a, b, run_a + run_len, a_hi, run_b + run_len, b_hi, max_cost, histogram, out)
    else:
        _emit_myers(a, b, a_lo, a_hi, b_lo, b_hi, max_cost, out)

    out.equal(suffix)


def diff_ids_patience(
    old: Span[UInt32, _],
    new: Span[UInt32, _],
    max_cost: UInt32 = 0,
    histogram: Bool = False,
) raises -> DiffResult:
    """Patience (or histogram) pre-anchored diff falling back to Myers on unanchored gaps."""
    var out = _Builder()
    _solve_anchored(old, new, 0, len(old), 0, len(new), max_cost, histogram, out)
    return DiffResult(out^.finish(), UInt32(len(old)), UInt32(len(new)))
