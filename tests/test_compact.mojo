from difpatch.api import apply_patch, apply_patch_bytes, diff_lines, unified_diff, unified_diff_bytes


def expect_eq(name: String, got: String, want: String) raises:
    if got != want:
        raise Error(name + ":\n--- got ---\n" + got + "\n--- want ---\n" + want)


def check_invariants(name: String, old: String, new: String) raises:
    var raw = diff_lines(old, new, compact=False)
    var cmp = diff_lines(old, new, compact=True)
    raw.validate()
    cmp.validate()
    if cmp.edit_distance() != raw.edit_distance():
        raise Error(
            name
            + ": edit distance changed ("
            + String(raw.edit_distance())
            + " -> "
            + String(cmp.edit_distance())
            + ")"
        )
    var patch = unified_diff(old, new, compact=True)
    var rebuilt = apply_patch(old, patch)
    if rebuilt != new:
        raise Error(name + ": round-trip failed")


def main() raises:
    # 1. Inserting a new brace-delimited function should not split the previous closing brace.
    var fn_old = (
        "func a() {\n"
        "    x()\n"
        "}\n"
    )
    var fn_new = (
        "func a() {\n"
        "    x()\n"
        "}\n"
        "\n"
        "func b() {\n"
        "    y()\n"
        "}\n"
    )
    check_invariants("brace insert", fn_old, fn_new)
    expect_eq(
        "brace insert patch",
        unified_diff(fn_old, fn_new, context=3),
        "--- a/f.txt\n"
        "+++ b/f.txt\n"
        "@@ -1,3 +1,7 @@\n"
        " func a() {\n"
        "     x()\n"
        " }\n"
        "+\n"
        "+func b() {\n"
        "+    y()\n"
        "+}\n",
    )

    # 2. Inserting a Python function between two functions separated by blank lines.
    var py_old = (
        "def a():\n"
        "    return 1\n"
        "\n"
        "def c():\n"
        "    return 3\n"
    )
    var py_new = (
        "def a():\n"
        "    return 1\n"
        "\n"
        "def b():\n"
        "    return 2\n"
        "\n"
        "def c():\n"
        "    return 3\n"
    )
    check_invariants("python insert", py_old, py_new)
    expect_eq(
        "python insert patch",
        unified_diff(py_old, py_new, context=2),
        "--- a/f.txt\n"
        "+++ b/f.txt\n"
        "@@ -2,4 +2,7 @@\n"
        "     return 1\n"
        " \n"
        "+def b():\n"
        "+    return 2\n"
        "+\n"
        " def c():\n"
        "     return 3\n",
    )

    # 3. Deleting an if-block when the outer function also ends with '}'.
    var del_old = (
        "void f() {\n"
        "    if (a) {\n"
        "        x();\n"
        "    }\n"
        "    if (b) {\n"
        "        y();\n"
        "    }\n"
        "}\n"
    )
    var del_new = (
        "void f() {\n"
        "    if (a) {\n"
        "        x();\n"
        "    }\n"
        "}\n"
    )
    check_invariants("brace delete", del_old, del_new)
    expect_eq(
        "brace delete patch",
        unified_diff(del_old, del_new, context=2),
        "--- a/f.txt\n"
        "+++ b/f.txt\n"
        "@@ -3,6 +3,3 @@\n"
        "         x();\n"
        "     }\n"
        "-    if (b) {\n"
        "-        y();\n"
        "-    }\n"
        " }\n",
    )

    # 4. Tie-breaker on repeated identical lines prefers the latest (bottom) position.
    var dup_old = "x\nx\nx\n"
    var dup_new = "x\nx\nx\nx\n"
    check_invariants("dup tiebreak", dup_old, dup_new)
    expect_eq(
        "dup tiebreak patch",
        unified_diff(dup_old, dup_new, context=1),
        "--- a/f.txt\n"
        "+++ b/f.txt\n"
        "@@ -3 +3,2 @@\n"
        " x\n"
        "+x\n",
    )

    # 5. Degenerate cases: empty, identical, all-insert, all-delete, single line.
    check_invariants("both empty", "", "")
    check_invariants("identical", fn_old, fn_old)
    check_invariants("all insert", "", "a\nb\n")
    check_invariants("all delete", "a\nb\n", "")
    check_invariants("single line", "a", "b")

    # 6. CRLF and missing trailing newline.
    var crlf_old = "a {\r\n    1\r\n}\r\n"
    var crlf_new = "a {\r\n    1\r\n}\r\n\r\nb {\r\n    2\r\n}"
    check_invariants("crlf no trailing nl", crlf_old, crlf_new)

    # 7. Large ambiguous run exceeding MAX_SLIDE (100).
    var many_old = String("")
    for _ in range(130):
        many_old += "same\n"
    var many_new = many_old + "same\n"
    check_invariants("large slide cap", many_old, many_new)
    expect_eq(
        "large slide ends at bottom",
        unified_diff(many_old, many_new, context=1),
        "--- a/f.txt\n"
        "+++ b/f.txt\n"
        "@@ -130 +130,2 @@\n"
        " same\n"
        "+same\n",
    )

    # 8. Non-UTF-8 bytes with leading spaces/tabs must not crash and must round-trip.
    var raw_old: List[Byte] = [
        0x20, 0xFF, 0x0A,
        0x09, 0x80, 0x0A,
        0x0A,
    ]
    var raw_new: List[Byte] = [
        0x20, 0xFF, 0x0A,
        0x09, 0x80, 0x0A,
        0x0A,
        0x20, 0xC3, 0x28, 0x0A,
    ]
    var raw_patch = unified_diff_bytes(Span(raw_old), Span(raw_new), compact=True)
    var raw_rebuilt = apply_patch_bytes(Span(raw_old), Span(raw_patch))
    if len(raw_rebuilt) != len(raw_new):
        raise Error("non-utf8 compact round-trip length mismatch")
    for i in range(len(raw_new)):
        if raw_rebuilt[i] != raw_new[i]:
            raise Error("non-utf8 compact round-trip byte mismatch")

    print("compact: PASS")
