from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

BIN = Path("build/difpatch")


def run(args: list[str], stdin_bytes: bytes | None = None) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        [str(BIN), *args],
        input=stdin_bytes,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )


def main() -> int:
    if not BIN.exists():
        print(f"missing {BIN}; run `pixi run build_cli` first", file=sys.stderr)
        return 1

    # --help and --version
    res = run(["--help"])
    assert res.returncode == 0 and b"usage:" in res.stdout, res
    res = run(["-h"])
    assert res.returncode == 0 and b"--version" in res.stdout, res
    res = run(["--version"])
    assert res.returncode == 0 and res.stdout.decode().strip() == "difpatch 0.2.0", res

    with tempfile.TemporaryDirectory(prefix="difpatch-cli-") as raw:
        tmp = Path(raw)
        old = tmp / "old.txt"
        new = tmp / "new.txt"
        patch = tmp / "patch.diff"
        out = tmp / "out.txt"
        old.write_text("a\nb\nc\n")
        new.write_text("a\nB\nc\n")

        # Unknown flags must error, not be treated as positional filenames.
        for bad in (["--bogus", str(old), str(new)], ["-x", str(old), str(new)], ["apply", "--nope", str(old), str(patch)]):
            res = run(bad)
            assert res.returncode != 0 and b"unknown option" in res.stderr, (bad, res)

        # Missing flag values must error cleanly.
        for bad in (["-U"], ["--context"], ["--max-cost"], ["--offset"], ["--fuzz"], ["-L"], ["--label"], ["-o"], ["--output"]):
            res = run(bad)
            assert res.returncode != 0 and b"needs a value" in res.stderr, (bad, res)

        # Inapplicable flags rejected per subcommand.
        for bad in (
            ["apply", "-U", "1", str(old), str(patch)],
            ["apply", "--context", "1", str(old), str(patch)],
            ["apply", "--max-cost", "10", str(old), str(patch)],
            ["apply", "-L", "x", str(old), str(patch)],
            ["apply", "--label", "x", str(old), str(patch)],
        ):
            res = run(bad)
            assert res.returncode != 0 and b"only valid with diff" in res.stderr, (bad, res)

        for bad in (
            ["diff", "--offset", "1", str(old), str(new)],
            ["diff", "--fuzz", "1", str(old), str(new)],
            ["diff", "-i", str(old), str(new)],
            ["diff", "--in-place", str(old), str(new)],
            ["--offset", "1", str(old), str(new)],
            ["-i", str(old), str(new)],
        ):
            res = run(bad)
            assert res.returncode != 0 and b"only valid with apply" in res.stderr, (bad, res)

        # -L / --label handling.
        res = run(["diff", "-L", "orig.txt", "--label", "mod.txt", str(old), str(new)])
        assert res.returncode == 0, res
        text = res.stdout.decode()
        assert text.startswith("--- orig.txt\n+++ mod.txt\n"), text
        patch.write_bytes(res.stdout)

        res = run(["diff", "-L", "only-old.txt", str(old), str(new)])
        assert res.returncode == 0, res
        assert res.stdout.decode().startswith("--- only-old.txt\n+++ b/f.txt\n"), res.stdout

        res = run(["diff", "-L", "a", "-L", "b", "-L", "c", str(old), str(new)])
        assert res.returncode != 0 and b"at most two" in res.stderr, res

        # -o / --output for diff and apply.
        res = run(["diff", "-L", "orig.txt", "-L", "mod.txt", str(old), str(new), "-o", str(out)])
        assert res.returncode == 0 and res.stdout == b"", res
        assert out.read_bytes() == patch.read_bytes()

        applied_out = tmp / "applied.txt"
        res = run(["apply", str(old), str(patch), "--output", str(applied_out)])
        assert res.returncode == 0 and res.stdout == b"", res
        assert applied_out.read_bytes() == new.read_bytes()

        # -i / --in-place on success and failure.
        target = tmp / "target.txt"
        target.write_bytes(old.read_bytes())
        res = run(["apply", "-i", str(target), str(patch)])
        assert res.returncode == 0 and res.stdout == b"", res
        assert target.read_bytes() == new.read_bytes()

        # Rejected patch leaves file untouched under -i.
        bad_target = tmp / "bad.txt"
        bad_target.write_text("x\ny\nz\n")
        res = run(["apply", "--in-place", str(bad_target), str(patch)])
        assert res.returncode != 0, res
        assert bad_target.read_text() == "x\ny\nz\n"

        # -i combined with -o or stdin FILE is rejected.
        res = run(["apply", "-i", "-o", str(out), str(old), str(patch)])
        assert res.returncode != 0 and b"cannot be used together" in res.stderr, res
        res = run(["apply", "-i", "-", str(patch)], stdin_bytes=old.read_bytes())
        assert res.returncode != 0 and b"stdin" in res.stderr, res

        # Stdin ('-') support for diff and apply.
        res = run(["diff", "-", str(new)], stdin_bytes=old.read_bytes())
        assert res.returncode == 0 and res.stdout == out.read_bytes().replace(b"--- orig.txt\n+++ mod.txt\n", b"--- a/f.txt\n+++ b/f.txt\n"), res
        default_patch = res.stdout

        res = run(["diff", str(old), "-"], stdin_bytes=new.read_bytes())
        assert res.returncode == 0 and res.stdout == default_patch, res

        res = run(["apply", str(old), "-"], stdin_bytes=default_patch)
        assert res.returncode == 0 and res.stdout == new.read_bytes(), res

        res = run(["apply", "-", str(patch)], stdin_bytes=old.read_bytes())
        assert res.returncode == 0 and res.stdout == new.read_bytes(), res

        # Both inputs as '-' rejected.
        res = run(["diff", "-", "-"], stdin_bytes=b"")
        assert res.returncode != 0 and b"only one input" in res.stderr, res
        res = run(["apply", "-", "-"], stdin_bytes=b"")
        assert res.returncode != 0 and b"only one input" in res.stderr, res

        # Multi-chunk stdin (> 64 KiB) and binary bytes.
        big_old = b"\x00\xffline\n" * 20000
        big_new = big_old + b"tail\n"
        big_old_path = tmp / "big_old.bin"
        big_new_path = tmp / "big_new.bin"
        big_old_path.write_bytes(big_old)
        big_new_path.write_bytes(big_new)
        stdin_diff = run(["diff", "-", str(big_new_path)], stdin_bytes=big_old)
        assert stdin_diff.returncode == 0, stdin_diff
        file_diff = run(["diff", str(big_old_path), str(big_new_path)])
        assert file_diff.returncode == 0 and stdin_diff.stdout == file_diff.stdout, file_diff
        apply_res = run(["apply", str(big_old_path), "-"], stdin_bytes=stdin_diff.stdout)
        assert apply_res.returncode == 0 and apply_res.stdout == big_new, apply_res

        # '--' end-of-options allows dash-prefixed filenames and filenames named 'apply'.
        dash_old = tmp / "-old.txt"
        dash_new = tmp / "-new.txt"
        dash_old.write_text("one\n")
        dash_new.write_text("two\n")
        res = run(["diff", "--", str(dash_old), str(dash_new)])
        assert res.returncode == 0 and b"-one\n+two\n" in res.stdout, res

        named_apply = tmp / "apply"
        named_apply.write_text("one\n")
        res = subprocess.run(
            [str(BIN.resolve()), "--", "apply", str(dash_new)],
            cwd=tmp,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
        assert res.returncode == 0 and b"-one\n+two\n" in res.stdout, res

        # Reverse apply (-R / --reverse) and rejection on diff.
        rev_target = tmp / "rev_target.txt"
        rev_target.write_bytes(big_new)
        res = run(["apply", "-R", str(rev_target), "-"], stdin_bytes=file_diff.stdout)
        assert res.returncode == 0 and res.stdout == big_old, res
        res = run(["apply", "--reverse", "-i", str(rev_target), "-"], stdin_bytes=file_diff.stdout)
        assert res.returncode == 0 and rev_target.read_bytes() == big_old, res
        res = run(["diff", "-R", str(big_old_path), str(big_new_path)])
        assert res.returncode != 0 and b"only valid with apply" in res.stderr, res

        # 3-way merge: clean merge, conflict exit code 1, --diff3, -L labels, -o, and invalid flags.
        m_base = tmp / "base.txt"
        m_ours = tmp / "ours.txt"
        m_theirs = tmp / "theirs.txt"
        m_out = tmp / "merged.txt"
        m_base.write_text("1\n2\n3\n4\n")
        m_ours.write_text("1\nTWO\n3\n4\n")
        m_theirs.write_text("1\n2\n3\nFOUR\n")
        res = run(["merge", str(m_base), str(m_ours), str(m_theirs)])
        assert res.returncode == 0 and res.stdout == b"1\nTWO\n3\nFOUR\n", res

        m_theirs_conflict = tmp / "theirs_conflict.txt"
        m_theirs_conflict.write_text("1\nZWEI\n3\n4\n")
        res = run([
            "merge",
            "--diff3",
            "-L", "MINE",
            "-L", "BASE",
            "-L", "THEIRS",
            "-o", str(m_out),
            str(m_base),
            str(m_ours),
            str(m_theirs_conflict),
        ])
        assert res.returncode == 1, res
        assert m_out.read_text() == (
            "1\n<<<<<<< MINE\nTWO\n||||||| BASE\n2\n=======\nZWEI\n>>>>>>> THEIRS\n3\n4\n"
        )
        res = run(["diff", "--diff3", str(old), str(new)])
        assert res.returncode != 0 and b"only valid with merge" in res.stderr, res

        # --patience and --histogram on diff, merge, and error cases.
        res = run(["diff", "--patience", str(old), str(new)])
        assert res.returncode == 0 and b"-b\n+B\n" in res.stdout, res
        res = run(["diff", "--histogram", str(old), str(new)])
        assert res.returncode == 0 and b"-b\n+B\n" in res.stdout, res
        res = run(["merge", "--histogram", str(m_base), str(m_ours), str(m_theirs)])
        assert res.returncode == 0 and res.stdout == b"1\nTWO\n3\nFOUR\n", res
        res = run(["diff", "--patience", "--histogram", str(old), str(new)])
        assert res.returncode != 0 and b"cannot be used together" in res.stderr, res
        res = run(["apply", "--patience", str(old), str(patch)])
        assert res.returncode != 0 and b"only valid with diff or merge" in res.stderr, res

    print("PASS test_cli")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
