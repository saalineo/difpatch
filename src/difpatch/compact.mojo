"""Post-pass diff compaction using Git's indent heuristic.

Slides standalone DELETE and INSERT runs across adjacent EQUAL lines to align
hunk boundaries on blank lines, block endings, and indentation drops while
preserving exact edit distance and DiffResult invariants.
"""

from difpatch.tokenize import Span32
from difpatch.types import DiffResult, EditOp, OpTag

comptime _MAX_SLIDE = 100
comptime _MAX_BLANK_SCAN = 10

# Penalty weights modeled after Git's xdiff/xdiffi.c indent heuristic (lower is better).
comptime _START_OF_FILE_PENALTY = -1
comptime _END_OF_FILE_PENALTY = -1
comptime _TOTAL_BLANK_WEIGHT = -30
comptime _TRAILING_BLANK_WEIGHT = 6
comptime _RELATIVE_INDENT_PENALTY = -4
comptime _RELATIVE_INDENT_WITH_BLANK_PENALTY = 10
comptime _RELATIVE_OUTDENT_PENALTY = 24
comptime _RELATIVE_OUTDENT_WITH_BLANK_PENALTY = 17
comptime _RELATIVE_DEDENT_PENALTY = 23
comptime _RELATIVE_DEDENT_WITH_BLANK_PENALTY = 17


def _line_indent(src: Span[Byte, _], span: Span32) -> Int:
    """Return leading indent width (tabs stop at 8), or -1 if the line is blank."""
    var start = Int(span.start)
    var end = start + Int(span.len)
    var col = 0
    for i in range(start, end):
        var b = src[i]
        if b == 32:  # ' '
            col += 1
        elif b == 9:  # '\t'
            col = (col + 8) & ~7
        elif b == 10 or b == 13:  # '\n', '\r'
            continue
        else:
            return col
    return -1


def _split_penalty(src: Span[Byte, _], spans: List[Span32], split_idx: Int) -> Int:
    """Score a hunk boundary immediately before line `split_idx` (lower is better)."""
    var n = len(spans)
    var score = 0

    if split_idx == 0:
        score += _START_OF_FILE_PENALTY
    if split_idx == n:
        score += _END_OF_FILE_PENALTY

    # Effective indent at or after the split, and trailing blanks before the split.
    var effective_indent = -1
    var post_blank = 0
    var i = split_idx
    while i < n:
        var ind = _line_indent(src, spans[i])
        if ind != -1:
            effective_indent = ind
            break
        if post_blank < _MAX_BLANK_SCAN:
            post_blank += 1
        i += 1

    var prev_indent = -1
    var pre_blank = 0
    var j = split_idx - 1
    while j >= 0:
        var ind = _line_indent(src, spans[j])
        if ind != -1:
            prev_indent = ind
            break
        if pre_blank < _MAX_BLANK_SCAN:
            pre_blank += 1
        j -= 1

    var total_blank = pre_blank + post_blank
    var any_blank = total_blank > 0
    score += _TOTAL_BLANK_WEIGHT * total_blank
    score += _TRAILING_BLANK_WEIGHT * post_blank

    if effective_indent != -1 and prev_indent != -1:
        if effective_indent > prev_indent:
            score += (
                _RELATIVE_INDENT_WITH_BLANK_PENALTY
                if any_blank
                else _RELATIVE_INDENT_PENALTY
            )
        elif effective_indent < prev_indent:
            # Prefer splitting on a dedent only when separated cleanly from the inner block.
            if post_blank > 0:
                score += _RELATIVE_OUTDENT_WITH_BLANK_PENALTY
            elif pre_blank > 0:
                score += _RELATIVE_DEDENT_WITH_BLANK_PENALTY
            else:
                score += _RELATIVE_OUTDENT_PENALTY
        else:
            if any_blank:
                score += _RELATIVE_DEDENT_WITH_BLANK_PENALTY
    elif prev_indent == -1 and effective_indent != -1 and any_blank:
        score += _RELATIVE_DEDENT_WITH_BLANK_PENALTY

    return score


def _is_standalone(ops: List[EditOp], idx: Int) -> Bool:
    var tag = ops[idx].tag
    if tag == OpTag.EQUAL:
        return False
    var opp = OpTag.INSERT if tag == OpTag.DELETE else OpTag.DELETE
    if idx > 0 and ops[idx - 1].tag == opp:
        return False
    if idx + 1 < len(ops) and ops[idx + 1].tag == opp:
        return False
    return True


def _normalize(var ops: List[EditOp]) -> List[EditOp]:
    """Drop empty ops, merge adjacent equal tags, keep DELETE before INSERT, and retile."""
    var out = List[EditOp](capacity=len(ops))
    for i in range(len(ops)):
        var op = ops[i].copy()
        if op.length == 0:
            continue
        if len(out) > 0 and out[len(out) - 1].tag == op.tag:
            out[len(out) - 1].length += op.length
        elif len(out) > 0 and out[len(out) - 1].tag == OpTag.INSERT and op.tag == OpTag.DELETE:
            # Preserve canonical DELETE-before-INSERT ordering if an EQUAL shrank to 0.
            var ins = out[len(out) - 1].copy()
            out[len(out) - 1] = op^
            out.append(ins^)
        else:
            out.append(op^)

    # Re-merge in case canonical swap placed two DELETEs or INSERTs together.
    var merged = List[EditOp](capacity=len(out))
    for i in range(len(out)):
        var op = out[i].copy()
        if len(merged) > 0 and merged[len(merged) - 1].tag == op.tag:
            merged[len(merged) - 1].length += op.length
        else:
            merged.append(op^)

    var old_cursor = UInt32(0)
    var new_cursor = UInt32(0)
    for i in range(len(merged)):
        merged[i].old_idx = old_cursor
        merged[i].new_idx = new_cursor
        var n = merged[i].length
        if merged[i].tag == OpTag.EQUAL:
            old_cursor += n
            new_cursor += n
        elif merged[i].tag == OpTag.DELETE:
            old_cursor += n
        else:
            new_cursor += n
    return merged^


def _best_shift(
    ids: Span[UInt32, _],
    src: Span[Byte, _],
    spans: List[Span32],
    start: Int,
    run_len: Int,
    max_back: Int,
    max_fwd: Int,
) -> Int:
    """Return optimal shift delta in [-back, +fwd]; ties break toward +fwd (latest)."""
    var back = 0
    while back < max_back and ids[start - 1 - back] == ids[start + run_len - 1 - back]:
        back += 1

    var fwd = 0
    while fwd < max_fwd and ids[start + fwd] == ids[start + run_len + fwd]:
        fwd += 1

    var total = back + fwd
    if total == 0:
        return 0
    if total > _MAX_SLIDE:
        return fwd

    var earliest = start - back
    var best_offset = total
    var best_score = _split_penalty(src, spans, earliest + total) + _split_penalty(
        src, spans, earliest + total + run_len
    )

    for offset in range(total):
        var s = earliest + offset
        var score = _split_penalty(src, spans, s) + _split_penalty(src, spans, s + run_len)
        if score < best_score:
            best_score = score
            best_offset = offset

    return (earliest + best_offset) - start


def compact_diff(
    var result: DiffResult,
    old_ids: Span[UInt32, _],
    old_bytes: Span[Byte, _],
    old_spans: List[Span32],
    new_ids: Span[UInt32, _],
    new_bytes: Span[Byte, _],
    new_spans: List[Span32],
) -> DiffResult:
    """Slide ambiguous DELETE/INSERT runs to readable line boundaries."""
    if len(result.ops) <= 1:
        return result^

    var ops = result.ops.copy()
    var out = List[EditOp](capacity=len(ops))

    for i in range(len(ops)):
        var op = ops[i].copy()
        if op.length == 0:
            continue
        if not _is_standalone(ops, i):
            out.append(op^)
            continue

        var max_back = (
            Int(out[len(out) - 1].length)
            if len(out) > 0 and out[len(out) - 1].tag == OpTag.EQUAL
            else 0
        )
        var max_fwd = (
            Int(ops[i + 1].length)
            if i + 1 < len(ops) and ops[i + 1].tag == OpTag.EQUAL
            else 0
        )

        var delta: Int
        if op.tag == OpTag.DELETE:
            delta = _best_shift(
                old_ids, old_bytes, old_spans, Int(op.old_idx), Int(op.length), max_back, max_fwd
            )
        else:
            delta = _best_shift(
                new_ids, new_bytes, new_spans, Int(op.new_idx), Int(op.length), max_back, max_fwd
            )

        if delta < 0:
            var k = UInt32(-delta)
            var last = len(out) - 1
            out[last].length -= k
            if out[last].length == 0:
                _ = out.pop()
            out.append(op^)
            if i + 1 < len(ops) and ops[i + 1].tag == OpTag.EQUAL:
                ops[i + 1].length += k
                ops[i + 1].old_idx -= k
                ops[i + 1].new_idx -= k
            else:
                out.append(EditOp(OpTag.EQUAL, 0, 0, k))
        elif delta > 0:
            var k = UInt32(delta)
            if len(out) > 0 and out[len(out) - 1].tag == OpTag.EQUAL:
                out[len(out) - 1].length += k
            else:
                out.append(EditOp(OpTag.EQUAL, 0, 0, k))
            out.append(op^)
            ops[i + 1].length -= k
            ops[i + 1].old_idx += k
            ops[i + 1].new_idx += k
        else:
            out.append(op^)

    result.ops = _normalize(out^)
    return result^
