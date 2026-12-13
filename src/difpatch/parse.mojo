@fieldwise_init
struct PatchLine(Copyable):
    var tag: UInt8      # ' ', '-' or '+'
    var start: UInt32   # payload offset in the patch text
    var len: UInt32     # payload bytes; includes the terminator unless no_eol
    var no_eol: Bool


struct ParsedHunk(Movable):
    var old_start: Int
    var old_count: Int
    var new_start: Int
    var new_count: Int
    var lines: List[PatchLine]
    var text_start: Int  # the hunk's own bytes in the patch, for reject output
    var text_end: Int

    def __init__(out self, old_start: Int, old_count: Int, new_start: Int, new_count: Int, text_start: Int):
        self.old_start = old_start
        self.old_count = old_count
        self.new_start = new_start
        self.new_count = new_count
        self.lines = List[PatchLine]()
        self.text_start = text_start
        self.text_end = text_start


struct ParsedPatch(Movable):
    var old_label: String
    var new_label: String
    var hunks: List[ParsedHunk]
    var inserted_bytes: Int
    var is_new_file: Bool
    var is_deleted_file: Bool
    var is_rename: Bool
    var is_binary: Bool
    var old_mode: String
    var new_mode: String
    var rename_from: String
    var rename_to: String

    def __init__(out self):
        self.old_label = ""
        self.new_label = ""
        self.hunks = List[ParsedHunk]()
        self.inserted_bytes = 0
        self.is_new_file = False
        self.is_deleted_file = False
        self.is_rename = False
        self.is_binary = False
        self.old_mode = ""
        self.new_mode = ""
        self.rename_from = ""
        self.rename_to = ""


def _starts_with(text: Span[Byte, _], pos: Int, lit: StringLiteral) -> Bool:
    var b = lit.as_bytes()
    if pos + len(b) > len(text):
        return False
    for i in range(len(b)):
        if text[pos + i] != b[i]:
            return False
    return True


def _line_end(text: Span[Byte, _], pos: Int) -> Int:
    for i in range(pos, len(text)):
        if text[i] == 10:
            return i + 1
    return len(text)


def _line_no(text: Span[Byte, _], pos: Int) -> Int:
    var n = 1
    for i in range(min(pos, len(text))):
        if text[i] == 10:
            n += 1
    return n


def _label(text: Span[Byte, _], pos: Int) -> String:
    var end = _line_end(text, pos)
    var stop = pos + 4
    while stop < end and text[stop] != 9 and text[stop] != 10 and text[stop] != 13:
        stop += 1
    return String(from_utf8_lossy=text[pos + 4 : stop])


def _digits(text: Span[Byte, _], mut p: Int, end: Int) raises -> Int:
    var start = p
    var v = 0
    while p < end and text[p] >= 48 and text[p] <= 57:
        v = v * 10 + Int(text[p] - 48)
        p += 1
        if v > 0x7FFFFFFF:
            raise Error("number too large")
    if p == start:
        raise Error("expected a number")
    return v


def _expect(text: Span[Byte, _], mut p: Int, lit: StringLiteral) raises:
    if not _starts_with(text, p, lit):
        raise Error("expected '" + String(lit) + "'")
    p += len(lit.as_bytes())


def _parse_header(text: Span[Byte, _], pos: Int, end: Int) raises -> ParsedHunk:
    var p = pos
    _expect(text, p, "@@ -")
    var a = _digits(text, p, end)
    var b = 1
    if p < end and text[p] == 44:
        p += 1
        b = _digits(text, p, end)
    _expect(text, p, " +")
    var c = _digits(text, p, end)
    var d = 1
    if p < end and text[p] == 44:
        p += 1
        d = _digits(text, p, end)
    _expect(text, p, " @@")
    if (a == 0 and b > 0) or (c == 0 and d > 0):
        raise Error("start line 0 needs a line count of 0")
    return ParsedHunk(a, b, c, d, pos)


def _mark_no_eol(text: Span[Byte, _], mut hunk: ParsedHunk, at: Int) raises:
    if len(hunk.lines) == 0 or hunk.lines[len(hunk.lines) - 1].no_eol:
        raise Error("difpatch parse: stray '\\ No newline' marker at line " + String(_line_no(text, at)))
    ref last = hunk.lines[len(hunk.lines) - 1]
    var end = Int(last.start) + Int(last.len)
    if text[end - 1] == 10:  # the patch's own line terminator is not file content
        last.len -= 1
    last.no_eol = True


def _is_blank(text: Span[Byte, _], start: Int, end: Int) -> Bool:
    for i in range(start, end):
        if text[i] != 32 and text[i] != 10 and text[i] != 13 and text[i] != 9:
            return False
    return True


def _is_signature(text: Span[Byte, _], pos: Int) -> Bool:
    """The `git format-patch` trailer: "-- " followed by version or custom signature text."""
    if not (_starts_with(text, pos, "-- \n") or _starts_with(text, pos, "-- \r\n")):
        return False
    var body = _line_end(text, pos)
    if body >= len(text) or _is_blank(text, body, len(text)):
        return False
    var p = body
    while p < len(text):
        var e = _line_end(text, p)
        if _starts_with(text, p, "@@ ") or _starts_with(text, p, "diff "):
            return False
        if _starts_with(text, p, "--- ") and _starts_with(text, e, "+++ "):
            return False
        p = e
    return True


def _trim_slice(text: Span[Byte, _], start: Int, end: Int) -> String:
    var stop = end
    while stop > start and (text[stop - 1] == 10 or text[stop - 1] == 13):
        stop -= 1
    return String(from_utf8_lossy=text[start:stop])


def _starts_with_file_header(text: Span[Byte, _], pos: Int) -> Bool:
    if _starts_with(text, pos, "diff "):
        return True
    var e = _line_end(text, pos)
    return _starts_with(text, pos, "--- ") and _starts_with(text, e, "+++ ")


def _parse_git_diff_labels(text: Span[Byte, _], pos: Int, end: Int, mut patch: ParsedPatch):
    """Best-effort label extraction from `diff --git a/old b/new` for hunkless entries."""
    if not _starts_with(text, pos, "diff --git "):
        return
    var stop = end
    while stop > pos and (text[stop - 1] == 10 or text[stop - 1] == 13):
        stop -= 1
    var start = pos + 11
    # Split at the last " b/" separator (byte-safe and handles spaces in simple paths).
    var split_at = -1
    var i = stop - 3
    while i >= start:
        if text[i] == 32 and text[i + 1] == 98 and text[i + 2] == 47:  # " b/"
            split_at = i
            break
        i -= 1
    if split_at >= 0:
        patch.old_label = String(from_utf8_lossy=text[start:split_at])
        patch.new_label = String(from_utf8_lossy=text[split_at + 1 : stop])


def _consume_extended_headers(text: Span[Byte, _], mut pos: Int, mut patch: ParsedPatch):
    var n = len(text)
    while pos < n:
        var e = _line_end(text, pos)
        if _starts_with(text, pos, "--- ") and _starts_with(text, e, "+++ "):
            return
        if _starts_with(text, pos, "old mode "):
            patch.old_mode = _trim_slice(text, pos + 9, e)
        elif _starts_with(text, pos, "new mode "):
            patch.new_mode = _trim_slice(text, pos + 9, e)
        elif _starts_with(text, pos, "new file mode "):
            patch.is_new_file = True
            patch.new_mode = _trim_slice(text, pos + 14, e)
        elif _starts_with(text, pos, "deleted file mode "):
            patch.is_deleted_file = True
            patch.old_mode = _trim_slice(text, pos + 18, e)
        elif _starts_with(text, pos, "rename from "):
            patch.is_rename = True
            patch.rename_from = _trim_slice(text, pos + 12, e)
        elif _starts_with(text, pos, "rename to "):
            patch.is_rename = True
            patch.rename_to = _trim_slice(text, pos + 10, e)
        elif (
            _starts_with(text, pos, "copy from ")
            or _starts_with(text, pos, "copy to ")
            or _starts_with(text, pos, "similarity index ")
            or _starts_with(text, pos, "dissimilarity index ")
            or _starts_with(text, pos, "index ")
        ):
            pass
        elif _starts_with(text, pos, "Binary files ") or _starts_with(text, pos, "GIT binary patch"):
            patch.is_binary = True
        else:
            return
        pos = e


def _parse_file_section(text: Span[Byte, _], mut pos: Int, mut signed_out: Bool) raises -> ParsedPatch:
    var patch = ParsedPatch()
    var n = len(text)
    if _starts_with(text, pos, "diff "):
        var e = _line_end(text, pos)
        _parse_git_diff_labels(text, pos, e, patch)
        pos = e
        _consume_extended_headers(text, pos, patch)

    var e = _line_end(text, pos)
    if pos < n and _starts_with(text, pos, "--- ") and _starts_with(text, e, "+++ "):
        patch.old_label = _label(text, pos)
        pos = e
        patch.new_label = _label(text, pos)
        pos = _line_end(text, pos)
        if patch.old_label == "/dev/null":
            patch.is_new_file = True
        if patch.new_label == "/dev/null":
            patch.is_deleted_file = True
    else:
        if patch.rename_from != "":
            patch.old_label = patch.rename_from
        if patch.rename_to != "":
            patch.new_label = patch.rename_to
        return patch^

    while pos < n:
        var le_hdr = _line_end(text, pos)
        if _starts_with(text, pos, "@@ "):
            var hunk: ParsedHunk
            try:
                hunk = _parse_header(text, pos, le_hdr)
            except err:
                raise Error("difpatch parse: malformed hunk header at line " + String(_line_no(text, pos)) + ": " + String(err))
            var old_rem = hunk.old_count
            var new_rem = hunk.new_count
            pos = le_hdr
            while old_rem > 0 or new_rem > 0:
                if pos >= n:
                    raise Error("difpatch parse: hunk " + String(len(patch.hunks) + 1) + " is truncated")
                var le = _line_end(text, pos)
                var c = text[pos]
                if c == 92:  # '\'
                    _mark_no_eol(text, hunk, pos)
                    pos = le
                    continue
                var tag = c
                var payload = pos + 1
                if c == 10 or (c == 13 and le - pos == 2):  # blank line: context with its trailing space stripped
                    tag = 32
                    payload = pos
                if tag == 32 and old_rem > 0 and new_rem > 0:
                    old_rem -= 1
                    new_rem -= 1
                elif tag == 45 and old_rem > 0:
                    old_rem -= 1
                elif tag == 43 and new_rem > 0:
                    new_rem -= 1
                    patch.inserted_bytes += le - payload
                else:
                    raise Error("difpatch parse: unexpected line " + String(_line_no(text, pos)) + " in hunk " + String(len(patch.hunks) + 1))
                hunk.lines.append(PatchLine(tag, UInt32(payload), UInt32(le - payload), False))
                pos = le
            if pos < n and text[pos] == 92:
                _mark_no_eol(text, hunk, pos)
                pos = _line_end(text, pos)
            var signed = _is_signature(text, pos)
            if pos < n and not signed:  # more hunk lines than the header promised
                var c = text[pos]
                var next_e = _line_end(text, pos)
                var next_file = (_starts_with(text, pos, "--- ") and _starts_with(text, next_e, "+++ ")) or _starts_with(text, pos, "diff ")
                if not next_file and (c == 32 or c == 43 or c == 45):
                    raise Error("difpatch parse: hunk " + String(len(patch.hunks) + 1) + " has more lines than its header counts")
            hunk.text_end = pos
            patch.hunks.append(hunk^)
            if signed:
                signed_out = True
                break
        elif _starts_with_file_header(text, pos):
            break
        elif _is_signature(text, pos):
            signed_out = True
            break
        elif _is_blank(text, pos, le_hdr):
            pos = le_hdr
        else:  # skipping it could silently drop a hunk with a damaged header
            raise Error("difpatch parse: unexpected text at line " + String(_line_no(text, pos)))
    return patch^


def parse_multi_patch(text: Span[Byte, _]) raises -> List[ParsedPatch]:
    """Parse a single- or multi-file unified diff (including git extended headers)."""
    var patches = List[ParsedPatch]()
    var n = len(text)
    var pos = 0
    while pos < n:
        if _starts_with_file_header(text, pos):
            break
        pos = _line_end(text, pos)
    if pos >= n:
        if not _is_blank(text, 0, n):
            raise Error("difpatch parse: no unified diff header found")
        return patches^  # blank patch = no changes

    var signed = False
    while pos < n and not signed:
        var e = _line_end(text, pos)
        if _is_signature(text, pos):
            break
        if _is_blank(text, pos, e):
            pos = e
            continue
        if _starts_with_file_header(text, pos):
            patches.append(_parse_file_section(text, pos, signed))
            continue
        raise Error("difpatch parse: unexpected text at line " + String(_line_no(text, pos)))
    return patches^


def parse_patch(text: Span[Byte, _]) raises -> ParsedPatch:
    var patches = parse_multi_patch(text)
    if len(patches) == 0:
        return ParsedPatch()
    if len(patches) > 1:
        raise Error("difpatch parse: multiple files in one patch are not supported")
    return patches.pop(0)


def reverse_patch(var patch: ParsedPatch) -> ParsedPatch:
    """Return the inverse patch: swap labels, metadata, hunk coordinates/counts, and +/- tags."""
    var old_label = patch.old_label
    patch.old_label = patch.new_label
    patch.new_label = old_label
    var was_new = patch.is_new_file
    patch.is_new_file = patch.is_deleted_file
    patch.is_deleted_file = was_new
    var old_mode = patch.old_mode
    patch.old_mode = patch.new_mode
    patch.new_mode = old_mode
    var rename_from = patch.rename_from
    patch.rename_from = patch.rename_to
    patch.rename_to = rename_from
    var inserted = 0
    for hi in range(len(patch.hunks)):
        ref h = patch.hunks[hi]
        var old_start = h.old_start
        var old_count = h.old_count
        h.old_start = h.new_start
        h.old_count = h.new_count
        h.new_start = old_start
        h.new_count = old_count
        for li in range(len(h.lines)):
            ref pl = h.lines[li]
            if pl.tag == 43:  # '+' -> '-'
                pl.tag = 45
            elif pl.tag == 45:  # '-' -> '+'
                pl.tag = 43
                inserted += Int(pl.len)
    patch.inserted_bytes = inserted
    return patch^
