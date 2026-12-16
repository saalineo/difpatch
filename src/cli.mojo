from std.sys import argv, exit, stdin, stdout

from difpatch.api import apply_patch_bytes, merge_bytes, unified_diff_bytes
from difpatch.merge import MergeOptions
from difpatch.types import DiffAlgorithm

comptime VERSION = "0.2.0"

comptime USAGE = """usage:
  difpatch [diff] OLD NEW [-U N] [--max-cost N] [-L LABEL]... [-o PATH]
  difpatch apply FILE PATCH [--offset N] [--fuzz N] [-R] [-i | -o PATH]
  difpatch merge BASE OURS THEIRS [--diff3] [--max-cost N] [-L LABEL]... [-o PATH]
  difpatch --version

Pass '-' for one input path to read from stdin. Use '--' before paths starting with '-'.

  -U N, --context N   context lines per hunk (default 3)
  --patience          use patience pre-anchoring on unique lines
  --histogram         use histogram pre-anchoring (patience + low-frequency fallback)
  --max-cost N        bound the diff search; faster on huge unrelated files, may not be minimal
  -L, --label LABEL   override ---/+++ or conflict labels (diff: old, new; merge: ours, base, theirs)
  --offset N          let hunks drift up to N lines (default 0: exact position only)
  --fuzz N            ignore up to N context lines at hunk ends (default 0)
  -R, --reverse       apply patch in reverse (apply only)
  -i, --in-place      overwrite FILE with the patched result (apply only)
  --diff3             include base section in conflict markers (merge only)
  -o, --output PATH   write output to PATH instead of stdout
  --version           print version and exit
  -h, --help          show this help and exit"""


def read_stdin_bytes() raises -> List[Byte]:
    var inp = stdin
    var out = List[Byte]()
    var buf = List[Byte](length=65536, fill=0)
    while True:
        var n = inp.read_bytes(Span(buf))
        if n <= 0:
            break
        out.extend(buf[:n])
    return out^


def read_bytes(path: String) raises -> List[Byte]:
    if path == "-":
        return read_stdin_bytes()
    var file = open(path, "r")
    var bytes = file.read_bytes()
    file.close()
    return bytes^


def write_file_bytes(path: String, data: List[Byte]) raises:
    var file = open(path, "w")
    file.write_bytes(data)
    file.close()


def number(flag: String, value: String) raises -> Int:
    try:
        var n = Int(value)
        if n < 0:
            raise Error("negative")
        return n
    except:
        raise Error(flag + " needs a non-negative integer, got '" + value + "'")


def need_value(args: List[String], index: Int, flag: String) raises -> String:
    if index + 1 >= len(args):
        raise Error(flag + " needs a value")
    return args[index + 1]


def main() raises:
    var raw_args = argv()
    var args = List[String](capacity=len(raw_args))
    for i in range(len(raw_args)):
        args.append(String(raw_args[i]))

    var positional = List[String]()
    var first_pos_after_dd = False
    var context = 3
    var max_cost = 0
    var offset = 0
    var fuzz = 0
    var labels = List[String]()
    var output_path = String("")
    var has_output = False
    var in_place = False
    var reverse = False
    var diff3 = False
    var algorithm = DiffAlgorithm.MYERS
    var algo_flag = String("")
    var context_flag = String("")
    var max_cost_flag = String("")
    var label_flag = String("")
    var offset_flag = String("")
    var fuzz_flag = String("")
    var end_of_options = False

    var i = 1
    while i < len(args):
        var arg = args[i]
        if end_of_options or arg == "-" or not arg.startswith("-"):
            if len(positional) == 0 and end_of_options:
                first_pos_after_dd = True
            positional.append(arg)
            i += 1
        elif arg == "--":
            end_of_options = True
            i += 1
        elif arg == "-h" or arg == "--help":
            print(USAGE)
            return
        elif arg == "--version":
            print("difpatch " + VERSION)
            return
        elif arg == "-R" or arg == "--reverse":
            reverse = True
            i += 1
        elif arg == "-i" or arg == "--in-place":
            in_place = True
            i += 1
        elif arg == "--diff3":
            diff3 = True
            i += 1
        elif arg == "--patience":
            if algo_flag != "" and algo_flag != arg:
                raise Error("--patience and --histogram cannot be used together")
            algorithm = DiffAlgorithm.PATIENCE
            algo_flag = arg
            i += 1
        elif arg == "--histogram":
            if algo_flag != "" and algo_flag != arg:
                raise Error("--patience and --histogram cannot be used together")
            algorithm = DiffAlgorithm.HISTOGRAM
            algo_flag = arg
            i += 1
        elif arg == "-U" or arg == "--context":
            context = number(arg, need_value(args, i, arg))
            context_flag = arg
            i += 2
        elif arg == "--max-cost":
            var n = number(arg, need_value(args, i, arg))
            if n > 0xFFFFFFFF:
                raise Error(arg + " must be at most 4294967295")
            max_cost = n
            max_cost_flag = arg
            i += 2
        elif arg == "--offset":
            offset = number(arg, need_value(args, i, arg))
            offset_flag = arg
            i += 2
        elif arg == "--fuzz":
            fuzz = number(arg, need_value(args, i, arg))
            fuzz_flag = arg
            i += 2
        elif arg == "-L" or arg == "--label":
            if len(labels) >= 3:
                raise Error("at most three -L/--label options may be specified")
            labels.append(need_value(args, i, arg))
            label_flag = arg
            i += 2
        elif arg == "-o" or arg == "--output":
            output_path = need_value(args, i, arg)
            has_output = True
            i += 2
        else:
            raise Error("unknown option: " + arg)

    var command = String("diff")
    if (
        not first_pos_after_dd
        and len(positional) > 0
        and (positional[0] == "diff" or positional[0] == "apply" or positional[0] == "merge")
    ):
        command = positional[0]
        _ = positional.pop(0)

    if command == "apply":
        if context_flag != "":
            raise Error(context_flag + " is only valid with diff")
        if max_cost_flag != "":
            raise Error(max_cost_flag + " is only valid with diff or merge")
        if label_flag != "":
            raise Error(label_flag + " is only valid with diff or merge")
        if diff3:
            raise Error("--diff3 is only valid with merge")
        if algo_flag != "":
            raise Error(algo_flag + " is only valid with diff or merge")
    elif command == "merge":
        if context_flag != "":
            raise Error(context_flag + " is only valid with diff")
        if offset_flag != "":
            raise Error(offset_flag + " is only valid with apply")
        if fuzz_flag != "":
            raise Error(fuzz_flag + " is only valid with apply")
        if in_place:
            raise Error("-i/--in-place is only valid with apply")
        if reverse:
            raise Error("-R/--reverse is only valid with apply")
    else:
        if len(labels) > 2:
            raise Error("at most two -L/--label options may be specified with diff")
        if offset_flag != "":
            raise Error(offset_flag + " is only valid with apply")
        if fuzz_flag != "":
            raise Error(fuzz_flag + " is only valid with apply")
        if in_place:
            raise Error("-i/--in-place is only valid with apply")
        if reverse:
            raise Error("-R/--reverse is only valid with apply")
        if diff3:
            raise Error("--diff3 is only valid with merge")

    if in_place and has_output:
        raise Error("-i/--in-place and -o/--output cannot be used together")

    var expected_pos = 3 if command == "merge" else 2
    if len(positional) != expected_pos:
        raise Error(USAGE)

    var stdin_count = 0
    for p in positional:
        if p == "-":
            stdin_count += 1
    if stdin_count > 1:
        raise Error("only one input may be read from stdin ('-')")
    if in_place and positional[0] == "-":
        raise Error("-i/--in-place cannot be used when reading FILE from stdin ('-')")

    var output = List[Byte]()
    var exit_code = 0
    if command == "merge":
        var ours_label = labels[0] if len(labels) >= 1 else positional[1]
        var base_label = labels[1] if len(labels) >= 2 else positional[0]
        var theirs_label = labels[2] if len(labels) >= 3 else positional[2]
        var base_bytes = read_bytes(positional[0])
        var ours_bytes = read_bytes(positional[1])
        var theirs_bytes = read_bytes(positional[2])
        var opts = MergeOptions(
            ours_label=ours_label,
            base_label=base_label,
            theirs_label=theirs_label,
            diff3=diff3,
            max_cost=UInt32(max_cost),
            algorithm=algorithm,
        )
        var report = merge_bytes(Span(base_bytes), Span(ours_bytes), Span(theirs_bytes), opts)
        if report.has_conflicts():
            exit_code = 1
        output = report^.take_output()
    else:
        var old_label = labels[0] if len(labels) >= 1 else String("a/f.txt")
        var new_label = labels[1] if len(labels) >= 2 else String("b/f.txt")

        var first = read_bytes(positional[0])
        var second = read_bytes(positional[1])
        if command == "apply":
            # FILE then PATCH; the result goes to stdout (or file) exactly as computed (no added newline).
            output = apply_patch_bytes(Span(first), Span(second), offset, fuzz, reverse)
        else:
            # unified_diff_bytes owns the ---/+++ header contract, including these default labels.
            output = unified_diff_bytes(
                Span(first), Span(second), context, old_label, new_label, UInt32(max_cost), True, algorithm
            )

    if has_output:
        write_file_bytes(output_path, output)
    elif in_place:
        write_file_bytes(positional[0], output)
    else:
        var out = stdout
        out.write_bytes(output)

    if exit_code != 0:
        exit(exit_code)
