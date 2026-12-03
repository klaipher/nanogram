"""Tests for tools/dev/native/check_accelerate.py. Run: python3 -m unittest discover -s tools/dev/tests -p 'test_check_accelerate.py'

The git tests build a superproject and a fork repository in a temporary directory (no network).
"""
import contextlib
import io
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

NATIVE = Path(__file__).resolve().parents[1] / "native"
REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(NATIVE))

import check_accelerate as accel  # noqa: E402

# The fork's src/kernels.rs as tinyasr has it (654ded3): the module behind the feature, and a call into it.
TINYASR_KERNELS = '''//! Kernels. With the `accelerate` feature on Apple targets, `Packed`
//! products go to Accelerate instead (`accelerate.rs`).
#[cfg(all(feature = "accelerate", target_vendor = "apple"))]
mod accelerate;

#[cfg(not(all(feature = "accelerate", target_vendor = "apple")))]
fn gemm_rows(a: &[f32], b: &Packed, bias: Option<&[f32]>, out: &mut [f32]) {
    blocked(a, b, bias, out);
}

#[cfg(all(feature = "accelerate", target_vendor = "apple"))]
fn gemm_rows(a: &[f32], b: &Packed, bias: Option<&[f32]>, out: &mut [f32]) {
    accelerate::gemm_rows(a, &b.data, b.n, b.k, bias, out);
}
'''

# tinylid's (cd5b4ae): the module re-exported.
TINYLID_KERNELS = '''#[cfg(not(all(feature = "accelerate", target_vendor = "apple")))]
const NR: usize = 8;
#[cfg(all(feature = "accelerate", target_vendor = "apple"))]
mod accelerate;
#[cfg(all(feature = "accelerate", target_vendor = "apple"))]
pub use accelerate::{Packed, gemm};
'''

# Upstream's kernels.rs: no feature, no module. A merge that takes this file drops Accelerate silently.
UPSTREAM_KERNELS = '''fn gemm_rows(a: &[f32], b: &Packed, bias: Option<&[f32]>, out: &mut [f32]) {
    blocked(a, b, bias, out);
}
'''

ACCELERATE_RS = '''//! `Packed` products on Accelerate: `cblas_sgemm`.
#![allow(unsafe_code)]

#[link(name = "Accelerate", kind = "framework")]
unsafe extern "C" {
    fn cblas_sgemm(order: i32, trans_a: i32, trans_b: i32, m: i32, n: i32, k: i32, alpha: f32, a: *const f32,
                   lda: i32, b: *const f32, ldb: i32, beta: f32, c: *mut f32, ldc: i32);
}

pub fn gemm_rows(a: &[f32], w: &[f32], n: usize, k: usize, bias: Option<&[f32]>, out: &mut [f32]) {
    unsafe {
        cblas_sgemm(101, 111, 112, 1, 1, 1, 1.0, a.as_ptr(), 1, w.as_ptr(), 1, 0.0, out.as_mut_ptr(), 1);
    }
}
'''

BUILD = '''load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("@rules_rust//rust:defs.bzl", "rust_library")

_FLAGS = ["-Copt-level=3"]

rust_library(
    name = "tinyasr_crate",
    crate_name = "tinyasr",
    crate_root = "tinyasr/src/lib.rs",
    srcs = glob(["tinyasr/src/**/*.rs"]),
    crate_features = [
        "std",
        "c-api",
        "accelerate",
    ],
    rustc_flags = _FLAGS,
)

objc_library(
    name = "TinyASR",
    hdrs = ["tinyasr/include/tinyasr.h"],
    sdk_frameworks = ["Accelerate"],
    deps = ["//third-party/nanogram-rust:nanogram_rust_archive"],
)
'''


def lid_build(text):
    return text.replace("tinyasr", "tinylid").replace("TinyASR", "TinyLID")


class KernelsTests(unittest.TestCase):
    def test_both_forks_kernels_pass(self):
        self.assertEqual(accel.kernels_problems(TINYASR_KERNELS), [])
        self.assertEqual(accel.kernels_problems(TINYLID_KERNELS), [])

    def test_upstream_kernels_fail(self):
        problems = accel.kernels_problems(UPSTREAM_KERNELS)
        self.assertTrue(any("mod accelerate" in p for p in problems), problems)
        self.assertTrue(any("accelerate::" in p for p in problems), problems)

    def test_commented_out_module_fails(self):
        text = TINYASR_KERNELS.replace("mod accelerate;", "// mod accelerate;")
        self.assertTrue(any("mod accelerate" in p for p in accel.kernels_problems(text)))

    def test_block_commented_module_fails(self):
        gate = '#[cfg(all(feature = "accelerate", target_vendor = "apple"))]\nmod accelerate;'
        text = TINYASR_KERNELS.replace(gate, "/*\n" + gate + "\n*/")
        problems = accel.kernels_problems(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("mod accelerate", problems[0])

    def test_a_route_only_in_a_comment_fails(self):
        text = TINYASR_KERNELS.replace("    accelerate::gemm_rows(a, &b.data, b.n, b.k, bias, out);",
                                       "    blocked(a, b, bias, out); // was accelerate::gemm_rows(a, &b.data, ...)")
        problems = accel.kernels_problems(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("accelerate::", problems[0])

    def test_module_only_under_a_negated_cfg_fails(self):
        text = TINYLID_KERNELS.replace('#[cfg(all(feature = "accelerate", target_vendor = "apple"))]\nmod accelerate;',
                                       '#[cfg(not(feature = "accelerate"))]\nmod accelerate;')
        self.assertTrue(any("mod accelerate" in p for p in accel.kernels_problems(text)))

    def test_module_under_a_cfg_without_the_feature_fails(self):
        text = TINYASR_KERNELS.replace('#[cfg(all(feature = "accelerate", target_vendor = "apple"))]\nmod accelerate;',
                                       '#[cfg(target_vendor = "apple")]\nmod accelerate;')
        self.assertTrue(any("mod accelerate" in p for p in accel.kernels_problems(text)))

    def test_predicate_order_does_not_matter(self):
        text = TINYASR_KERNELS.replace('all(feature = "accelerate", target_vendor = "apple"))]\nmod',
                                       'all(target_vendor = "apple", feature = "accelerate"))]\nmod')
        self.assertEqual(accel.kernels_problems(text), [])

    def test_module_without_a_call_into_it_fails(self):
        text = TINYASR_KERNELS.replace("accelerate::gemm_rows(", "blocked(")
        problems = accel.kernels_problems(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("accelerate::", problems[0])

    def test_a_negation_of_another_predicate_keeps_the_gate(self):
        text = TINYASR_KERNELS.replace('#[cfg(all(feature = "accelerate", target_vendor = "apple"))]\nmod accelerate;',
                                       '#[cfg(all(feature = "accelerate", not(target_os = "watchos")))]\nmod accelerate;')
        self.assertEqual(accel.kernels_problems(text), [])

    def test_the_feature_negated_inside_a_group_fails(self):
        text = TINYASR_KERNELS.replace('#[cfg(all(feature = "accelerate", target_vendor = "apple"))]\nmod accelerate;',
                                       '#[cfg(all(target_vendor = "apple", not(feature = "accelerate")))]\nmod accelerate;')
        self.assertTrue(any("mod accelerate" in p for p in accel.kernels_problems(text)))


class CommentAndStringTests(unittest.TestCase):
    """Comments are stripped left to right, as rustc reads them: markers inside strings and inside the other kind of
    comment are text, block comments nest, and a path or call written inside a string literal is not code."""

    GATE = '#[cfg(feature = "accelerate")]\nmod accelerate;\n'

    def test_a_block_opener_inside_a_line_comment_keeps_the_code(self):
        text = "// a stray /* in a line comment\n" + self.GATE + "fn f() { accelerate::g(); }\n/* a later block */\n"
        self.assertEqual(accel.kernels_problems(text), [])

    def test_a_line_comment_marker_inside_a_string_keeps_the_code(self):
        text = self.GATE + 'fn f() { let url = "http://example.com"; accelerate::g(url); }\n'
        self.assertEqual(accel.kernels_problems(text), [])

    def test_nested_block_comments_hide_everything_inside(self):
        text = "/* outer /* inner */\n" + self.GATE + "fn f() { accelerate::g(); }\n*/\n"
        self.assertEqual(len(accel.kernels_problems(text)), 2)

    def test_a_route_inside_a_string_does_not_count(self):
        text = self.GATE + 'fn f() { panic!("accelerate::g failed"); }\n'
        problems = accel.kernels_problems(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("accelerate::", problems[0])

    def test_char_literals_lifetimes_and_raw_strings_are_read_as_rust(self):
        text = (self.GATE + "fn f<'a>(x: &'a str) -> char { let q = '\"'; let e = '\\''; "
                'let r = r#"a "quoted" // thing"#; let b = b"/*"; accelerate::g(x); q }\n')
        self.assertEqual(accel.kernels_problems(text), [])

    def test_a_cblas_sgemm_call_only_in_a_string_does_not_count(self):
        text = ACCELERATE_RS.replace("        cblas_sgemm(101", '        log("cblas_sgemm(101) failed"); other(101')
        problems = accel.accelerate_problems(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("never calls", problems[0])


class AccelerateFileTests(unittest.TestCase):
    def test_declared_and_called_passes(self):
        self.assertEqual(accel.accelerate_problems(ACCELERATE_RS), [])

    def test_missing_file_fails(self):
        problems = accel.accelerate_problems(None)
        self.assertEqual(len(problems), 1)
        self.assertIn("src/kernels/accelerate.rs", problems[0])

    def test_declared_but_never_called_fails(self):
        text = ACCELERATE_RS.replace("        cblas_sgemm(101", "        other(101")
        problems = accel.accelerate_problems(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("never calls", problems[0])

    def test_no_cblas_sgemm_fails(self):
        text = ACCELERATE_RS.replace("cblas_sgemm", "vDSP_mmul")
        self.assertTrue(accel.accelerate_problems(text))

    def test_cblas_sgemm_only_in_comments_fails(self):
        text = "//! Uses `cblas_sgemm`.\n// fn cblas_sgemm(\n// cblas_sgemm(1)\npub fn gemm_rows() {}\n"
        self.assertEqual(len(accel.accelerate_problems(text)), 2)


class BuildTests(unittest.TestCase):
    def test_build_passes(self):
        self.assertEqual(accel.build_problems(BUILD, "tinyasr", "TinyASR"), [])

    def test_feature_dropped_fails(self):
        text = BUILD.replace('        "accelerate",\n', "")
        problems = accel.build_problems(text, "tinyasr", "TinyASR")
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("crate_features", problems[0])

    def test_feature_only_in_a_comment_fails(self):
        text = BUILD.replace('        "accelerate",\n', '        # "accelerate",\n')
        self.assertEqual(len(accel.build_problems(text, "tinyasr", "TinyASR")), 1)

    def test_framework_dropped_fails(self):
        text = BUILD.replace('    sdk_frameworks = ["Accelerate"],\n', "")
        problems = accel.build_problems(text, "tinyasr", "TinyASR")
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("sdk_frameworks", problems[0])

    def test_features_from_a_variable_and_a_concatenation(self):
        text = BUILD.replace('crate_features = [\n        "std",\n        "c-api",\n        "accelerate",\n    ],',
                             'crate_features = _BASE + ["accelerate"],')
        text = text.replace("_FLAGS = [", '_BASE = ["std", "c-api"]\n_FLAGS = [')
        self.assertEqual(accel.build_problems(text, "tinyasr", "TinyASR"), [])

    def test_a_select_is_reported_not_guessed(self):
        text = BUILD.replace('crate_features = [\n        "std",\n        "c-api",\n        "accelerate",\n    ],',
                             'crate_features = select({"//conditions:default": ["accelerate"]}),')
        problems = accel.build_problems(text, "tinyasr", "TinyASR")
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("plain list", problems[0])

    def test_missing_targets_fail(self):
        problems = accel.build_problems(BUILD, "tinylid", "TinyLID")
        self.assertEqual(len(problems), 2, problems)

    def test_unparseable_build_fails(self):
        self.assertEqual(len(accel.build_problems("rust_library(\n", "tinyasr", "TinyASR")), 1)

    def test_this_repository_build_files_pass(self):
        for target in accel.TARGETS:
            text = (REPO / target.build).read_text()
            self.assertEqual(accel.build_problems(text, target.crate, target.objc), [], target.build)


def git(cwd, *args, input=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    result = subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
                             "-c", "init.defaultBranch=main"] + list(args),
                            cwd=cwd, env=env, check=True, capture_output=True, text=True, input=input)
    return result.stdout.strip()


def write(root, rel, text):
    path = Path(root) / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


class GitTests(unittest.TestCase):
    """A superproject with the two BUILD files and two gitlinks, each fork a nested repository at its submodule path."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "app"
        self.root.mkdir()
        git(self.root, "init", "-q")
        write(self.root, "third-party/tinyasr/BUILD", BUILD)
        write(self.root, "third-party/tinylid/BUILD", lid_build(BUILD))
        self.pins = {}
        for target, kernels in (("tinyasr", TINYASR_KERNELS), ("tinylid", TINYLID_KERNELS)):
            sub = self.root / "third-party" / target / target
            sub.mkdir(parents=True)
            git(sub, "init", "-q")
            self.pins[target] = self.fork_commit(target, kernels, ACCELERATE_RS)
        self.commit_pins()

    def tearDown(self):
        self.tmp.cleanup()

    def fork_commit(self, target, kernels, accelerate_rs):
        sub = self.root / "third-party" / target / target
        write(sub, "src/kernels.rs", kernels)
        path = sub / "src/kernels/accelerate.rs"
        if accelerate_rs is None:
            if path.exists():
                path.unlink()
        else:
            write(sub, "src/kernels/accelerate.rs", accelerate_rs)
        git(sub, "add", "-A")
        git(sub, "commit", "-q", "--allow-empty", "-m", "c")
        return git(sub, "rev-parse", "HEAD")

    def commit_pins(self, message="pins"):
        for target, pin in self.pins.items():
            git(self.root, "update-index", "--add", "--cacheinfo", "160000,{},third-party/{}/{}".format(pin, target, target))
        git(self.root, "add", "third-party/tinyasr/BUILD", "third-party/tinylid/BUILD")
        git(self.root, "commit", "-q", "--allow-empty", "-m", message)
        return git(self.root, "rev-parse", "HEAD")

    def test_good_pins_pass(self):
        problems, skips = accel.check(self.root, ["HEAD"])
        self.assertEqual((problems, skips), ([], []))

    def test_upstream_kernels_at_the_pin_fail(self):
        self.pins["tinyasr"] = self.fork_commit("tinyasr", UPSTREAM_KERNELS, ACCELERATE_RS)
        self.commit_pins()
        problems, skips = accel.check(self.root, ["HEAD"])
        self.assertEqual(skips, [])
        self.assertTrue(problems)
        self.assertTrue(all("tinyasr" in p and self.pins["tinyasr"][:10] in p for p in problems), problems)

    def test_accelerate_rs_gone_at_the_pin_fails(self):
        self.pins["tinylid"] = self.fork_commit("tinylid", TINYLID_KERNELS, None)
        self.commit_pins()
        problems, _ = accel.check(self.root, ["HEAD"])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("src/kernels/accelerate.rs", problems[0])

    def test_reads_the_pin_not_the_submodule_checkout(self):
        bad = self.fork_commit("tinyasr", UPSTREAM_KERNELS, None)
        self.pins["tinyasr"] = bad
        self.commit_pins()
        git(self.root / "third-party/tinyasr/tinyasr", "checkout", "-q", "HEAD~1")  # the checkout is the good commit
        problems, _ = accel.check(self.root, ["HEAD"])
        self.assertTrue(problems)

    def test_reads_the_given_revision(self):
        good = git(self.root, "rev-parse", "HEAD")
        self.pins["tinyasr"] = self.fork_commit("tinyasr", UPSTREAM_KERNELS, ACCELERATE_RS)
        self.commit_pins()
        self.assertEqual(accel.check(self.root, [good]), ([], []))
        self.assertTrue(accel.check(self.root, ["HEAD"])[0])

    def test_build_is_read_from_the_revision(self):
        write(self.root, "third-party/tinylid/BUILD", lid_build(BUILD).replace('        "accelerate",\n', ""))
        bad = self.commit_pins()
        write(self.root, "third-party/tinylid/BUILD", lid_build(BUILD))  # fixed in the working tree only
        problems, _ = accel.check(self.root, [bad])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("third-party/tinylid/BUILD", problems[0])

    def test_unfetched_pin_is_a_skip(self):
        self.pins["tinylid"] = "1" * 40
        self.commit_pins()
        problems, skips = accel.check(self.root, ["HEAD"])
        self.assertEqual(problems, [])
        self.assertEqual(len(skips), 1, skips)
        self.assertIn("tinylid", skips[0])
        self.assertIn("git submodule update --init --depth 1 third-party/tinylid/tinylid", skips[0])

    def test_uninitialised_submodule_is_a_skip(self):
        sub = self.root / "third-party/tinyasr/tinyasr"
        subprocess.run(["rm", "-rf", str(sub)], check=True)
        sub.mkdir()  # what `git worktree add` leaves for a submodule nobody initialised
        problems, skips = accel.check(self.root, ["HEAD"])
        self.assertEqual(problems, [])
        self.assertEqual(len(skips), 1, skips)
        self.assertIn("not initialised", skips[0])

    def test_skipped_submodule_still_checks_build(self):
        subprocess.run(["rm", "-rf", str(self.root / "third-party/tinyasr/tinyasr")], check=True)
        write(self.root, "third-party/tinyasr/BUILD", BUILD.replace('    sdk_frameworks = ["Accelerate"],\n', ""))
        self.commit_pins()
        problems, skips = accel.check(self.root, ["HEAD"])
        self.assertEqual(len(skips), 1, skips)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("sdk_frameworks", problems[0])

    def test_an_upstream_import_is_skipped_not_failed(self):
        """`tg sync-upstream` commits upstream's tree as is (trailer Upstream-Commit); the `upstream` branch is pushed
        with it. Upstream has neither the fork's kernel nor the BUILD lines, so the check does not apply there."""
        write(self.root, "third-party/tinyasr/BUILD", BUILD.replace('        "accelerate",\n', ""))
        self.pins["tinyasr"] = self.fork_commit("tinyasr", UPSTREAM_KERNELS, None)
        regular = self.commit_pins("Speech: a merge that lost Accelerate")
        imported = self.commit_pins("Import upstream Telegram-iOS release-13.6\n\nUpstream-Tag: release-13.6\n"
                                    "Upstream-Commit: " + "f" * 40 + "\n")
        self.assertTrue(accel.check(self.root, [regular])[0])
        problems, skips = accel.check(self.root, [imported])
        self.assertEqual(problems, [])
        self.assertEqual(len(skips), 1, skips)
        self.assertIn("upstream import", skips[0])

    def test_a_trailer_like_line_in_the_body_is_not_an_import(self):
        """Only the trailer block counts: a line in the middle of the message does not make a commit an import."""
        self.pins["tinyasr"] = self.fork_commit("tinyasr", UPSTREAM_KERNELS, ACCELERATE_RS)
        bad = self.commit_pins("Speech: take upstream's kernels\n\nUpstream-Commit: " + "f" * 40 + "\nwas the base.\n\n"
                               "More text, no trailers.\n")
        problems, skips = accel.check(self.root, [bad])
        self.assertTrue(problems)
        self.assertEqual(skips, [])

    def test_a_merge_with_the_trailer_is_checked(self):
        """The merge of an import into ours is checked even when its message carries the trailer."""
        git(self.root, "switch", "-q", "-c", "side")
        side = self.commit_pins("side")
        git(self.root, "switch", "-q", "main")
        self.pins["tinyasr"] = self.fork_commit("tinyasr", UPSTREAM_KERNELS, ACCELERATE_RS)
        self.commit_pins("Speech: take upstream's kernels")
        git(self.root, "merge", "-q", "--no-ff", "-m", "Merge upstream\n\nUpstream-Commit: " + "f" * 40, side)
        problems, skips = accel.check(self.root, ["HEAD"])
        self.assertTrue(problems)
        self.assertEqual(skips, [])

    def test_gitlink_gone_fails(self):
        git(self.root, "rm", "-q", "--cached", "third-party/tinylid/tinylid")
        git(self.root, "commit", "-q", "-m", "drop")
        problems, _ = accel.check(self.root, ["HEAD"])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("third-party/tinylid/tinylid", problems[0])

    def test_a_revision_from_before_the_crates_is_a_skip(self):
        """An archived branch or tag from before 13.5 never had the crates: nothing there can drop the feature."""
        blob = git(self.root, "hash-object", "-w", "--stdin", input="old\n")
        tree = git(self.root, "mktree", input="100644 blob {}\tREADME\n".format(blob))
        old = git(self.root, "commit-tree", tree, "-m", "before the speech crates")
        problems, skips = accel.check(self.root, [old])
        self.assertEqual(problems, [])
        self.assertEqual(len(skips), 2, skips)
        self.assertTrue(all("predates" in s for s in skips), skips)

    def test_a_crate_dropped_by_a_merge_from_a_side_branch_fails(self):
        """The first parent never had tinylid, the merged side did, and the merge dropped it: still a removal."""
        blob = git(self.root, "hash-object", "-w", "--stdin", input=lid_build(BUILD))
        readme = git(self.root, "hash-object", "-w", "--stdin", input="old\n")

        def tree(*entries):
            return git(self.root, "mktree", input="".join("{} {} {}\t{}\n".format(*e) for e in entries))

        plain = tree(("100644", "blob", readme, "README"))
        crate = tree(("100644", "blob", blob, "BUILD"), ("160000", "commit", self.pins["tinylid"], "tinylid"))
        with_crate = tree(("100644", "blob", readme, "README"),
                          ("040000", "tree", tree(("040000", "tree", crate, "tinylid")), "third-party"))
        base = git(self.root, "commit-tree", plain, "-m", "base")
        ours = git(self.root, "commit-tree", plain, "-p", base, "-m", "ours")
        side = git(self.root, "commit-tree", with_crate, "-p", base, "-m", "side adds tinylid")
        merge = git(self.root, "commit-tree", plain, "-p", ours, "-p", side, "-m", "merge, dropping tinylid")
        problems, skips = accel.check(self.root, [merge])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("tinylid", problems[0])
        self.assertIn("removed", problems[0])
        self.assertEqual(len(skips), 1, skips)  # tinyasr was never there
        self.assertIn("predates", skips[0])

    def test_a_crate_removed_later_fails(self):
        """A revision whose history had the crate and lost both BUILD and pin (a move, a bad merge) is not a skip."""
        git(self.root, "rm", "-q", "--cached", "third-party/tinylid/tinylid", "third-party/tinylid/BUILD")
        git(self.root, "commit", "-q", "-m", "drop tinylid")
        problems, skips = accel.check(self.root, ["HEAD"])
        self.assertEqual(skips, [])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("removed", problems[0])

    def test_main_exit_codes(self):
        def main(*args):
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()) as err:
                return accel.main(["--root", str(self.root), "--quiet"] + list(args)), err.getvalue()

        self.assertEqual(main(), (0, ""))
        self.pins["tinyasr"] = self.fork_commit("tinyasr", UPSTREAM_KERNELS, ACCELERATE_RS)
        self.commit_pins()
        code, err = main()
        self.assertEqual(code, 1)
        self.assertIn("tinyasr at " + self.pins["tinyasr"][:10], err)
        self.assertEqual(main("--rev", "no-such-revision")[0], 2)


if __name__ == "__main__":
    unittest.main()
