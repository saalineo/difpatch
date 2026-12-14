from difpatch import MergeOptions, merge, merge_bytes


def expect_eq(name: String, got: String, want: String) raises:
    if got != want:
        raise Error(name + ": got\n" + got + "\nwant\n" + want)


def expect_conflicts(name: String, count: Int, want: Int) raises:
    if count != want:
        raise Error(name + ": conflict count " + String(count) + " != " + String(want))


def test_identities() raises:
    var base = "a\nb\nc\n"
    var ours = "a\nB\nc\n"
    var theirs = "a\nb\nC\nd\n"

    var r1 = merge(base, base, base)
    expect_conflicts("all-equal conflicts", r1.conflict_count(), 0)
    expect_eq("all-equal", String(from_utf8=r1.output), base)

    var r2 = merge(base, base, theirs)
    expect_conflicts("only-theirs conflicts", r2.conflict_count(), 0)
    expect_eq("only-theirs", String(from_utf8=r2.output), theirs)

    var r3 = merge(base, ours, base)
    expect_conflicts("only-ours conflicts", r3.conflict_count(), 0)
    expect_eq("only-ours", String(from_utf8=r3.output), ours)

    var r4 = merge(base, ours, ours)
    expect_conflicts("both-identical conflicts", r4.conflict_count(), 0)
    expect_eq("both-identical", String(from_utf8=r4.output), ours)


def test_disjoint_and_adjacent() raises:
    var base = "1\n2\n3\n4\n5\n6\n"
    var ours = "1\nTWO\n3\n4\n5\n6\n"
    var theirs = "1\n2\n3\n4\nFIVE\n6\n"
    var r = merge(base, ours, theirs)
    expect_conflicts("disjoint conflicts", r.conflict_count(), 0)
    expect_eq("disjoint", String(from_utf8=r.output), "1\nTWO\n3\n4\nFIVE\n6\n")

    # Adjacent non-empty edits: ours replaces [1, 3), theirs replaces [3, 5).
    var adj_base = "0\n1\n2\n3\n4\n5\n"
    var adj_ours = "0\nA\nB\n3\n4\n5\n"
    var adj_theirs = "0\n1\n2\nC\nD\n5\n"
    var adj = merge(adj_base, adj_ours, adj_theirs)
    expect_conflicts("adjacent conflicts", adj.conflict_count(), 0)
    expect_eq("adjacent", String(from_utf8=adj.output), "0\nA\nB\nC\nD\n5\n")


def test_false_conflict_and_true_conflict() raises:
    var base = "1\n2\n3\n4\n5\n"
    var ours = "1\nX\n3\n4\n5\n"
    var theirs = "1\nX\n3\nFOUR\n5\n"
    var r = merge(base, ours, theirs)
    expect_conflicts("false-conflict count", r.conflict_count(), 0)
    expect_eq("false-conflict", String(from_utf8=r.output), "1\nX\n3\nFOUR\n5\n")

    var t_conflict = "1\nY\n3\n4\n5\n"
    var c = merge(base, ours, t_conflict)
    expect_conflicts("true-conflict count", c.conflict_count(), 1)
    expect_eq(
        "true-conflict",
        String(from_utf8=c.output),
        "1\n<<<<<<< ours\nX\n=======\nY\n>>>>>>> theirs\n3\n4\n5\n",
    )


def test_partial_overlap_and_diff3() raises:
    var base = "a\nb\nc\nd\ne\n"
    var ours = "a\nB1\nC1\nd\ne\n"
    var theirs = "a\nb\nC2\nD2\ne\n"
    var opts = MergeOptions(
        ours_label="HEAD",
        base_label="ANCESTOR",
        theirs_label="feature",
        diff3=True,
    )
    var r = merge(base, ours, theirs, opts)
    expect_conflicts("partial-overlap diff3 count", r.conflict_count(), 1)
    expect_eq(
        "partial-overlap diff3",
        String(from_utf8=r.output),
        "a\n<<<<<<< HEAD\nB1\nC1\nd\n||||||| ANCESTOR\nb\nc\nd\n=======\nb\nC2\nD2\n>>>>>>> feature\ne\n",
    )


def test_insertions_at_same_point_and_boundary() raises:
    var base = "a\nb\nc\n"
    var ours_ins = "a\nX\nb\nc\n"
    var theirs_same_ins = "a\nX\nb\nc\n"
    var theirs_diff_ins = "a\nY\nb\nc\n"

    var r_same = merge(base, ours_ins, theirs_same_ins)
    expect_conflicts("same-insert count", r_same.conflict_count(), 0)
    expect_eq("same-insert", String(from_utf8=r_same.output), "a\nX\nb\nc\n")

    var r_diff = merge(base, ours_ins, theirs_diff_ins)
    expect_conflicts("diff-insert count", r_diff.conflict_count(), 1)
    expect_eq(
        "diff-insert",
        String(from_utf8=r_diff.output),
        "a\n<<<<<<< ours\nX\n=======\nY\n>>>>>>> theirs\nb\nc\n",
    )

    # Pure insert at boundary of a deletion conflicts.
    var theirs_del = "a\nc\n"
    var r_bound = merge(base, ours_ins, theirs_del)
    expect_conflicts("insert-at-delete-boundary count", r_bound.conflict_count(), 1)
    expect_eq(
        "insert-at-delete-boundary",
        String(from_utf8=r_bound.output),
        "a\n<<<<<<< ours\nX\nb\n=======\n>>>>>>> theirs\nc\n",
    )


def test_eof_no_newline_and_empty() raises:
    var base = "a\nb"
    var ours = "a\nb1"
    var theirs = "a\nb2"
    var r = merge(base, ours, theirs)
    expect_conflicts("no-nl-eof count", r.conflict_count(), 1)
    expect_eq(
        "no-nl-eof",
        String(from_utf8=r.output),
        "a\n<<<<<<< ours\nb1\n=======\nb2\n>>>>>>> theirs\n",
    )

    var e_clean = merge("", "hello\n", "")
    expect_conflicts("empty-base clean count", e_clean.conflict_count(), 0)
    expect_eq("empty-base clean", String(from_utf8=e_clean.output), "hello\n")

    var e_conf = merge("", "hello\n", "world\n")
    expect_conflicts("empty-base conflict count", e_conf.conflict_count(), 1)
    expect_eq(
        "empty-base conflict",
        String(from_utf8=e_conf.output),
        "<<<<<<< ours\nhello\n=======\nworld\n>>>>>>> theirs\n",
    )


def test_invalid_options() raises:
    try:
        _ = merge_bytes("a\n".as_bytes(), "b\n".as_bytes(), "c\n".as_bytes(), MergeOptions(ours_label="bad\nlabel"))
    except e:
        if "line breaks" not in String(e):
            raise Error("unexpected error: " + String(e))
        return
    raise Error("expected invalid label error")


def main() raises:
    test_identities()
    test_disjoint_and_adjacent()
    test_false_conflict_and_true_conflict()
    test_partial_overlap_and_diff3()
    test_insertions_at_same_point_and_boundary()
    test_eof_no_newline_and_empty()
    test_invalid_options()
    print("merge: PASS")
