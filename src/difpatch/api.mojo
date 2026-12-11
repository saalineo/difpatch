from difpatch.apply import ApplyOptions, apply_report
from difpatch.hunks import group_hunks
from difpatch.format import format_patch_bytes
from difpatch.myers import diff_ids
from difpatch.parse import parse_patch
from difpatch.types import DiffResult
from difpatch.tokenize import LineSplitter, tokenize_pair


def myers_diff(old: Span[UInt32, _], new: Span[UInt32, _], max_cost: UInt32 = 0) raises -> DiffResult:
    return diff_ids(old, new, max_cost)


def diff_lines(old: String, new: String, max_cost: UInt32 = 0) raises -> DiffResult:
    var pair = tokenize_pair(old.as_bytes(), new.as_bytes(), LineSplitter())
    return diff_ids(Span(pair.old.ids), Span(pair.new.ids), max_cost)


def unified_diff_bytes(
    old: Span[Byte, _],
    new: Span[Byte, _],
    context: Int = 3,
    old_label: String = "a/f.txt",
    new_label: String = "b/f.txt",
    max_cost: UInt32 = 0,
) raises -> List[Byte]:
    """Unified diff of old -> new as raw bytes; empty when they are identical."""
    # The API owns ---/+++ headers; the CLI only supplies its default labels.
    var pair = tokenize_pair(old, new, LineSplitter())
    var result = diff_ids(Span(pair.old.ids), Span(pair.new.ids), max_cost)
    var hunks = group_hunks(result.ops, context)
    return format_patch_bytes(hunks, old, pair.old.spans, new, pair.new.spans, old_label, new_label)


def unified_diff(
    old: String,
    new: String,
    context: Int = 3,
    old_label: String = "a/f.txt",
    new_label: String = "b/f.txt",
    max_cost: UInt32 = 0,
) raises -> String:
    """Unified diff of old -> new; empty string when they are identical."""
    var out = unified_diff_bytes(old.as_bytes(), new.as_bytes(), context, old_label, new_label, max_cost)
    return String(from_utf8=out)


def apply_patch_bytes(
    original: Span[Byte, _], patch: Span[Byte, _], max_offset: Int = 0, max_fuzz: Int = 0
) raises -> List[Byte]:
    """Apply a single-file unified diff over raw bytes. Strict by default: every hunk
    must match exactly where it says. Any rejected hunk raises; use apply_report for a dry run."""
    var parsed = parse_patch(patch)
    var report = apply_report(original, patch, parsed, ApplyOptions(max_offset, max_fuzz))
    for result in report.results:
        if not result.applied:
            raise Error(result.message)
    return report^.take_output()


def apply_patch(
    original: String, patch: String, max_offset: Int = 0, max_fuzz: Int = 0
) raises -> String:
    """Apply a single-file unified diff. Strict by default: every hunk must match
    exactly where it says. Any rejected hunk raises; use apply_report for a dry run."""
    var out = apply_patch_bytes(original.as_bytes(), patch.as_bytes(), max_offset, max_fuzz)
    return String(from_utf8=out)
