from difpatch.apply import ApplyOptions, apply_report
from difpatch.compact import compact_diff
from difpatch.hunks import group_hunks
from difpatch.format import format_patch_bytes
from difpatch.merge import MergeOptions, MergeReport, merge_report
from difpatch.myers import diff_ids
from difpatch.parse import parse_patch, reverse_patch
from difpatch.patience import diff_ids_patience
from difpatch.types import DiffAlgorithm, DiffResult
from difpatch.tokenize import LineSplitter, tokenize_pair


def _diff_tokens(
    old: Span[UInt32, _],
    new: Span[UInt32, _],
    max_cost: UInt32,
    algorithm: UInt32,
) raises -> DiffResult:
    if algorithm == DiffAlgorithm.PATIENCE:
        return diff_ids_patience(old, new, max_cost, histogram=False)
    if algorithm == DiffAlgorithm.HISTOGRAM:
        return diff_ids_patience(old, new, max_cost, histogram=True)
    if algorithm == DiffAlgorithm.MYERS:
        return diff_ids(old, new, max_cost)
    raise Error("difpatch: unknown diff algorithm " + String(algorithm))


def myers_diff(old: Span[UInt32, _], new: Span[UInt32, _], max_cost: UInt32 = 0) raises -> DiffResult:
    return diff_ids(old, new, max_cost)


def patience_diff(old: Span[UInt32, _], new: Span[UInt32, _], max_cost: UInt32 = 0) raises -> DiffResult:
    return diff_ids_patience(old, new, max_cost, histogram=False)


def histogram_diff(old: Span[UInt32, _], new: Span[UInt32, _], max_cost: UInt32 = 0) raises -> DiffResult:
    return diff_ids_patience(old, new, max_cost, histogram=True)


def diff_lines(
    old: String,
    new: String,
    max_cost: UInt32 = 0,
    compact: Bool = True,
    algorithm: UInt32 = DiffAlgorithm.MYERS,
) raises -> DiffResult:
    var old_bytes = old.as_bytes()
    var new_bytes = new.as_bytes()
    var pair = tokenize_pair(old_bytes, new_bytes, LineSplitter())
    var result = _diff_tokens(Span(pair.old.ids), Span(pair.new.ids), max_cost, algorithm)
    if compact:
        result = compact_diff(
            result^,
            Span(pair.old.ids),
            old_bytes,
            pair.old.spans,
            Span(pair.new.ids),
            new_bytes,
            pair.new.spans,
        )
    return result^


def unified_diff_bytes(
    old: Span[Byte, _],
    new: Span[Byte, _],
    context: Int = 3,
    old_label: String = "a/f.txt",
    new_label: String = "b/f.txt",
    max_cost: UInt32 = 0,
    compact: Bool = True,
    algorithm: UInt32 = DiffAlgorithm.MYERS,
) raises -> List[Byte]:
    """Unified diff of old -> new as raw bytes; empty when they are identical."""
    # The API owns ---/+++ headers; the CLI only supplies its default labels.
    var pair = tokenize_pair(old, new, LineSplitter())
    var result = _diff_tokens(Span(pair.old.ids), Span(pair.new.ids), max_cost, algorithm)
    if compact:
        result = compact_diff(
            result^,
            Span(pair.old.ids),
            old,
            pair.old.spans,
            Span(pair.new.ids),
            new,
            pair.new.spans,
        )
    var hunks = group_hunks(result.ops, context)
    return format_patch_bytes(hunks, old, pair.old.spans, new, pair.new.spans, old_label, new_label)


def unified_diff(
    old: String,
    new: String,
    context: Int = 3,
    old_label: String = "a/f.txt",
    new_label: String = "b/f.txt",
    max_cost: UInt32 = 0,
    compact: Bool = True,
    algorithm: UInt32 = DiffAlgorithm.MYERS,
) raises -> String:
    """Unified diff of old -> new; empty string when they are identical."""
    var out = unified_diff_bytes(
        old.as_bytes(), new.as_bytes(), context, old_label, new_label, max_cost, compact, algorithm
    )
    return String(from_utf8=out)


def apply_patch_bytes(
    original: Span[Byte, _],
    patch: Span[Byte, _],
    max_offset: Int = 0,
    max_fuzz: Int = 0,
    reverse: Bool = False,
) raises -> List[Byte]:
    """Apply a single-file unified diff over raw bytes. Strict by default: every hunk
    must match exactly where it says. Any rejected hunk raises; use apply_report for a dry run."""
    var parsed = parse_patch(patch)
    if reverse:
        parsed = reverse_patch(parsed^)
    var report = apply_report(original, patch, parsed, ApplyOptions(max_offset, max_fuzz))
    for result in report.results:
        if not result.applied:
            raise Error(result.message)
    return report^.take_output()


def apply_patch(
    original: String,
    patch: String,
    max_offset: Int = 0,
    max_fuzz: Int = 0,
    reverse: Bool = False,
) raises -> String:
    """Apply a single-file unified diff. Strict by default: every hunk must match
    exactly where it says. Any rejected hunk raises; use apply_report for a dry run."""
    var out = apply_patch_bytes(original.as_bytes(), patch.as_bytes(), max_offset, max_fuzz, reverse)
    return String(from_utf8=out)


def merge_bytes(
    base: Span[Byte, _],
    ours: Span[Byte, _],
    theirs: Span[Byte, _],
    options: MergeOptions = MergeOptions(),
) raises -> MergeReport:
    """Three-way merge of ours and theirs relative to base over raw bytes."""
    return merge_report(base, ours, theirs, options)


def merge(
    base: String,
    ours: String,
    theirs: String,
    options: MergeOptions = MergeOptions(),
) raises -> MergeReport:
    """Three-way merge of ours and theirs relative to base."""
    return merge_report(base.as_bytes(), ours.as_bytes(), theirs.as_bytes(), options)
