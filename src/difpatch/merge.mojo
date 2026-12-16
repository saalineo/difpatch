"""Three-way merge over line-tokenized byte buffers."""

from difpatch.compact import compact_diff
from difpatch.myers import diff_ids
from difpatch.patience import diff_ids_patience
from difpatch.tokenize import LineSplitter, Span32, TokenizedPair, tokenize_pair
from difpatch.types import DiffAlgorithm, DiffResult, OpTag


struct MergeOptions(Copyable):
    var ours_label: String
    var base_label: String
    var theirs_label: String
    var diff3: Bool
    var marker_size: Int
    var max_cost: UInt32
    var compact: Bool
    var algorithm: UInt32

    def __init__(
        out self,
        ours_label: String = "ours",
        base_label: String = "base",
        theirs_label: String = "theirs",
        diff3: Bool = False,
        marker_size: Int = 7,
        max_cost: UInt32 = 0,
        compact: Bool = True,
        algorithm: UInt32 = DiffAlgorithm.MYERS,
    ):
        self.ours_label = ours_label
        self.base_label = base_label
        self.theirs_label = theirs_label
        self.diff3 = diff3
        self.marker_size = marker_size
        self.max_cost = max_cost
        self.compact = compact
        self.algorithm = algorithm


@fieldwise_init
struct MergeConflict(Copyable):
    """Line ranges (0-based, half-open) of a single conflict in all three inputs."""

    var base_start: UInt32
    var base_end: UInt32
    var ours_start: UInt32
    var ours_end: UInt32
    var theirs_start: UInt32
    var theirs_end: UInt32


struct MergeReport(Movable):
    """Merged byte output and any conflicts encountered."""

    var output: List[Byte]
    var conflicts: List[MergeConflict]

    def __init__(out self, var output: List[Byte], var conflicts: List[MergeConflict]):
        self.output = output^
        self.conflicts = conflicts^

    def has_conflicts(self) -> Bool:
        return len(self.conflicts) > 0

    def conflict_count(self) -> Int:
        return len(self.conflicts)

    def take_output(deinit self) -> List[Byte]:
        return self.output^


@fieldwise_init
struct _Change(ImplicitlyCopyable):
    var base_start: Int
    var base_end: Int
    var side_start: Int
    var side_end: Int


@fieldwise_init
struct _SideDiff(Movable):
    var pair: TokenizedPair
    var changes: List[_Change]


def _validate_label(label: String) raises:
    for b in label.as_bytes():
        if b == 10 or b == 13:
            raise Error("difpatch merge: labels cannot contain line breaks")


def _extract_changes(diff: DiffResult) -> List[_Change]:
    var changes = List[_Change]()
    var active = False
    var b_start = 0
    var b_end = 0
    var s_start = 0
    var s_end = 0
    for op in diff.ops:
        if op.tag == OpTag.EQUAL:
            if active:
                changes.append(_Change(b_start, b_end, s_start, s_end))
                active = False
        else:
            if not active:
                b_start = Int(op.old_idx)
                b_end = b_start
                s_start = Int(op.new_idx)
                s_end = s_start
                active = True
            if op.tag == OpTag.DELETE:
                b_end += Int(op.length)
            else:
                s_end += Int(op.length)
    if active:
        changes.append(_Change(b_start, b_end, s_start, s_end))
    return changes^


def _cluster_overlaps(c_start: Int, c_end: Int, ch: _Change) -> Bool:
    """Whether a change overlaps or touches a cluster [c_start, c_end) on base.

    Adjacent non-empty edits (e.g. [2, 4) and [4, 6)) do not overlap and merge
    cleanly; a pure insertion at a boundary does conflict with an edit there.
    """
    var c_empty = c_start == c_end
    var ch_empty = ch.base_start == ch.base_end
    if c_empty and ch_empty:
        return c_start == ch.base_start
    if c_empty:
        return ch.base_start <= c_start and c_start <= ch.base_end
    if ch_empty:
        return c_start <= ch.base_start and ch.base_start <= c_end
    return max(c_start, ch.base_start) < min(c_end, ch.base_end)


def _byte_range(spans: List[Span32], start_line: Int, end_line: Int) -> Tuple[Int, Int]:
    if start_line >= end_line:
        return (0, 0)
    var s = Int(spans[start_line].start)
    var last = spans[end_line - 1]
    var e = Int(last.start) + Int(last.len)
    return (s, e)


def _slices_equal(
    a: Span[Byte, _],
    a_start: Int,
    a_end: Int,
    b: Span[Byte, _],
    b_start: Int,
    b_end: Int,
) -> Bool:
    var len_a = a_end - a_start
    var len_b = b_end - b_start
    if len_a != len_b:
        return False
    for k in range(len_a):
        if a[a_start + k] != b[b_start + k]:
            return False
    return True


def _emit_slice(mut out: List[Byte], src: Span[Byte, _], start: Int, end: Int):
    if end > start:
        out.extend(src[start:end])


def _ensure_newline(mut out: List[Byte]):
    if len(out) > 0 and out[len(out) - 1] != 10:
        out.append(10)


def _emit_marker(mut out: List[Byte], ch: Byte, count: Int, label: String):
    for _ in range(count):
        out.append(ch)
    if label != "":
        out.append(32)
        out.extend(label.as_bytes())
    out.append(10)


def _diff_side(
    base: Span[Byte, _],
    side: Span[Byte, _],
    max_cost: UInt32,
    compact: Bool,
    algorithm: UInt32,
) raises -> _SideDiff:
    var pair = tokenize_pair(base, side, LineSplitter())
    var result: DiffResult
    if algorithm == DiffAlgorithm.PATIENCE:
        result = diff_ids_patience(Span(pair.old.ids), Span(pair.new.ids), max_cost, histogram=False)
    elif algorithm == DiffAlgorithm.HISTOGRAM:
        result = diff_ids_patience(Span(pair.old.ids), Span(pair.new.ids), max_cost, histogram=True)
    elif algorithm == DiffAlgorithm.MYERS:
        result = diff_ids(Span(pair.old.ids), Span(pair.new.ids), max_cost)
    else:
        raise Error("difpatch: unknown diff algorithm " + String(algorithm))
    if compact:
        result = compact_diff(
            result^,
            Span(pair.old.ids),
            base,
            pair.old.spans,
            Span(pair.new.ids),
            side,
            pair.new.spans,
        )
    var changes = _extract_changes(result)
    return _SideDiff(pair^, changes^)


def merge_report(
    base: Span[Byte, _],
    ours: Span[Byte, _],
    theirs: Span[Byte, _],
    options: MergeOptions = MergeOptions(),
) raises -> MergeReport:
    """Three-way merge of ours and theirs relative to base over raw bytes."""
    _validate_label(options.ours_label)
    _validate_label(options.base_label)
    _validate_label(options.theirs_label)
    if options.marker_size < 1:
        raise Error("difpatch merge: marker_size must be at least 1")

    var ours_diff = _diff_side(base, ours, options.max_cost, options.compact, options.algorithm)
    var theirs_diff = _diff_side(base, theirs, options.max_cost, options.compact, options.algorithm)
    ref base_spans = ours_diff.pair.old.spans
    ref ours_spans = ours_diff.pair.new.spans
    ref ours_changes = ours_diff.changes
    ref theirs_spans = theirs_diff.pair.new.spans
    ref theirs_changes = theirs_diff.changes

    var out = List[Byte]()
    var conflicts = List[MergeConflict]()

    var base_cursor = 0
    var i = 0
    var j = 0
    var ours_delta = 0
    var theirs_delta = 0

    while i < len(ours_changes) or j < len(theirs_changes):
        var take_ours = False
        if j >= len(theirs_changes):
            take_ours = True
        elif i < len(ours_changes):
            var oc = ours_changes[i]
            var tc = theirs_changes[j]
            if oc.base_start < tc.base_start or (
                oc.base_start == tc.base_start and oc.base_end <= tc.base_end
            ):
                take_ours = True

        var c_start: Int
        var c_end: Int
        if take_ours:
            c_start = ours_changes[i].base_start
            c_end = ours_changes[i].base_end
        else:
            c_start = theirs_changes[j].base_start
            c_end = theirs_changes[j].base_end

        # Emit unchanged base lines before this edit cluster.
        var b_eq_s: Int
        var b_eq_e: Int
        b_eq_s, b_eq_e = _byte_range(base_spans, base_cursor, c_start)
        _emit_slice(out, base, b_eq_s, b_eq_e)

        var ours_start = c_start + ours_delta
        var theirs_start = c_start + theirs_delta
        var has_ours = False
        var has_theirs = False

        if take_ours:
            var oc = ours_changes[i]
            ours_delta += (oc.side_end - oc.side_start) - (oc.base_end - oc.base_start)
            i += 1
            has_ours = True
        else:
            var tc = theirs_changes[j]
            theirs_delta += (tc.side_end - tc.side_start) - (tc.base_end - tc.base_start)
            j += 1
            has_theirs = True

        # Grow cluster while either side's next change overlaps [c_start, c_end).
        while True:
            var grew = False
            if i < len(ours_changes) and _cluster_overlaps(c_start, c_end, ours_changes[i]):
                var oc = ours_changes[i]
                if oc.base_start < c_start:
                    c_start = oc.base_start
                if oc.base_end > c_end:
                    c_end = oc.base_end
                ours_delta += (oc.side_end - oc.side_start) - (oc.base_end - oc.base_start)
                i += 1
                has_ours = True
                grew = True
            if j < len(theirs_changes) and _cluster_overlaps(c_start, c_end, theirs_changes[j]):
                var tc = theirs_changes[j]
                if tc.base_start < c_start:
                    c_start = tc.base_start
                if tc.base_end > c_end:
                    c_end = tc.base_end
                theirs_delta += (tc.side_end - tc.side_start) - (tc.base_end - tc.base_start)
                j += 1
                has_theirs = True
                grew = True
            if not grew:
                break

        var ours_end = c_end + ours_delta
        var theirs_end = c_end + theirs_delta

        var o_bs: Int
        var o_be: Int
        o_bs, o_be = _byte_range(ours_spans, ours_start, ours_end)
        var t_bs: Int
        var t_be: Int
        t_bs, t_be = _byte_range(theirs_spans, theirs_start, theirs_end)

        if has_ours and not has_theirs:
            _emit_slice(out, ours, o_bs, o_be)
        elif has_theirs and not has_ours:
            _emit_slice(out, theirs, t_bs, t_be)
        elif _slices_equal(ours, o_bs, o_be, theirs, t_bs, t_be):
            # Identical edits on both sides resolve cleanly.
            _emit_slice(out, ours, o_bs, o_be)
        else:
            conflicts.append(
                MergeConflict(
                    UInt32(c_start),
                    UInt32(c_end),
                    UInt32(ours_start),
                    UInt32(ours_end),
                    UInt32(theirs_start),
                    UInt32(theirs_end),
                )
            )
            _ensure_newline(out)
            _emit_marker(out, 60, options.marker_size, options.ours_label)  # '<'
            _emit_slice(out, ours, o_bs, o_be)
            _ensure_newline(out)
            if options.diff3:
                _emit_marker(out, 124, options.marker_size, options.base_label)  # '|'
                var b_bs: Int
                var b_be: Int
                b_bs, b_be = _byte_range(base_spans, c_start, c_end)
                _emit_slice(out, base, b_bs, b_be)
                _ensure_newline(out)
            _emit_marker(out, 61, options.marker_size, "")  # '='
            _emit_slice(out, theirs, t_bs, t_be)
            _ensure_newline(out)
            _emit_marker(out, 62, options.marker_size, options.theirs_label)  # '>'

        base_cursor = c_end

    # Emit trailing unchanged base lines.
    var b_tail_s: Int
    var b_tail_e: Int
    b_tail_s, b_tail_e = _byte_range(base_spans, base_cursor, len(base_spans))
    _emit_slice(out, base, b_tail_s, b_tail_e)

    return MergeReport(out^, conflicts^)
