"""tools/dev/upstream-sync/sync.py: the merge dry run, with local git repositories only (no network, no build)."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SYNC_DIR = Path(__file__).resolve().parents[1] / "upstream-sync"
sys.path.insert(0, str(SYNC_DIR))
import sync  # noqa: E402

AREAS = [{"name": "App", "prefixes": ["Telegram/"]}, {"name": "Libs", "prefixes": ["third-party/"]}]
PINS = [{"name": "tgcalls", "path": "submodules/tgcalls", "upstream_url": "x"},
        {"name": "other", "path": "submodules/other", "upstream_url": "y"}]
SHA_A, SHA_B, SHA_C = "a" * 40, "b" * 40, "c" * 40


def g(cwd, *args, **kw):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", "-C", str(cwd), *args], check=True,
                          capture_output=True, text=True, **kw).stdout.strip()


def write(root, files):
    for name, text in files.items():
        path = Path(root) / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)


def commit_all(root, message, links):
    """`git add -A` would drop a gitlink whose directory does not exist, so the links are set after it."""
    g(root, "add", "-A")
    for path, sha in links.items():
        g(root, "update-index", "--add", "--cacheinfo", f"160000,{sha},{path}")
    g(root, "commit", "-q", "-m", message)


class Parsing(unittest.TestCase):
    def test_clean_merge_is_the_tree_alone(self):
        result = sync.parse_merge_tree("abc123\n")
        self.assertEqual((result.tree, result.conflicts, result.messages), ("abc123", [], []))

    def test_conflicts_then_messages(self):
        text = "abc\nTelegram/a.swift\nbuild-system/x.json\n\nAuto-merging Telegram/a.swift\nCONFLICT (content): Merge conflict in Telegram/a.swift\n"
        result = sync.parse_merge_tree(text)
        self.assertEqual(result.conflicts, ["Telegram/a.swift", "build-system/x.json"])
        self.assertEqual(len(result.conflict_messages), 1)

    def test_area_grouping_orders_by_size_and_falls_back_to_the_path(self):
        grouped = sync.group_by_area(["Telegram/a", "Telegram/b", "third-party/x", "docs/guide/a.md", "README.md"], AREAS)
        self.assertEqual(list(grouped)[0], "App")
        self.assertEqual(sync.area_of("docs/guide/a.md", AREAS), "docs/guide")
        self.assertEqual(sync.area_of("README.md", AREAS), "(top level)")

    def test_gitlinks_and_pin_changes(self):
        links = sync.parse_gitlinks(f"160000 commit {SHA_A}\tsubmodules/tgcalls\n100644 blob {SHA_B}\tsubmodules/file\n")
        self.assertEqual(links, {"submodules/tgcalls": SHA_A})
        changes = sync.pin_changes({"submodules/tgcalls": SHA_A, "submodules/other": SHA_B},
                                   {"submodules/tgcalls": SHA_C, "submodules/other": SHA_B}, {"submodules/tgcalls": SHA_A}, PINS)
        self.assertEqual([(c.name, c.old, c.new, c.ours) for c in changes], [("tgcalls", SHA_A, SHA_C, SHA_A)])

    def test_config_file_loads(self):
        config = sync.load_config()
        self.assertTrue(config["pins"] and config["areas"])
        for pin in config["pins"]:
            self.assertEqual(bool(pin.get("fork_url")), bool(pin.get("fork_branch")), pin["name"])


class MovedLibraries(unittest.TestCase):
    LIBS = [{"name": "lib", "paths": ["third-party/lib/"], "fork_url": "https://example/lib.git", "fork_branch": "nanogram"},
            {"name": "pin", "paths": ["third-party/pin/"], "official_url": "https://example/pin.git", "official_tag": "v1"}]

    def test_changes_are_routed_to_the_library_that_owns_the_path(self):
        found = sync.moved_library_changes(["third-party/lib/a.c", "third-party/pin/b.c", "Telegram/x.swift"], self.LIBS)
        self.assertEqual(found, {"lib": ["third-party/lib/a.c"], "pin": ["third-party/pin/b.c"]})
        self.assertIn("nanogram", sync.moved_library_target(self.LIBS[0]))
        self.assertIn("bump the submodule", sync.moved_library_target(self.LIBS[1]))

    def test_shipped_config_names_a_target_for_every_moved_library(self):
        config = sync.load_config()
        names = {lib["name"] for lib in config["moved_libraries"]}
        for wanted in ("FFmpeg", "openh264", "rnnoise", "libprisma", "sqlcipher-amalgamation", "libyuv", "boringssl", "quickjs",
                       "widget-sandbox", "twidget", "ogg", "opus", "opusfile", "libwebp", "boost_regex", "wamr"):
            self.assertIn(wanted, names)

    def test_report_lists_the_fork_to_patch(self):
        config = {"areas": AREAS, "moved_libraries": self.LIBS, "base_commit": "x"}
        result = sync.MergeResult(tree="t")
        text = sync.format_report("v2", config, "main", result, ["third-party/lib/a.c"], [])
        self.assertIn("lib: 1 file(s) -> patch fork https://example/lib.git branch nanogram", text)


class RemovedLibraries(unittest.TestCase):
    LIBS = [{"name": "gone", "paths": ["third-party/gone/"], "note": "deleted: unused"}]

    def test_shipped_config_lists_the_deleted_libraries(self):
        names = {lib["name"] for lib in sync.load_config()["removed_libraries"]}
        self.assertEqual(names, {"libjxl", "XMLCoder", "Swift2D", "mozjpeg", "bazel-rules submodules"})

    def test_report_names_the_deleted_library(self):
        config = {"areas": AREAS, "removed_libraries": self.LIBS, "base_commit": "x"}
        text = sync.format_report("v2", config, "main", sync.MergeResult(tree="t"),
                                  ["third-party/gone/a.c", "Telegram/x.swift"], [])
        self.assertIn("gone: 1 file(s); deleted: unused", text)

    def test_report_is_quiet_without_changes(self):
        config = {"areas": AREAS, "removed_libraries": self.LIBS, "base_commit": "x"}
        text = sync.format_report("v2", config, "main", sync.MergeResult(tree="t"), ["Telegram/x.swift"], [])
        self.assertIn("Removed libraries: upstream did not change", text)


class KeptInTree(unittest.TestCase):
    LIBS = [{"name": "kept", "paths": ["third-party/kept/"], "note": "upstream's vendoring, merged in place"}]

    def test_shipped_config_lists_upstreams_in_tree_vendoring(self):
        config = sync.load_config()
        names = {lib["name"] for lib in config["kept_in_tree"]}
        self.assertTrue({"svt-av1", "lean-runtime", "SwiftMath"} <= names, names)
        moved = {lib["name"] for lib in config["moved_libraries"]}
        self.assertFalse(names & moved, "a library is either kept in the tree or moved, not both")

    def test_shipped_config_watches_the_new_submodule_pins(self):
        pins = {pin["name"]: pin for pin in sync.load_config()["pins"]}
        for name in ("tgcalls", "webrtc", "mtproto-engine", "libvpx", "tinyasr", "tinylid", "wallet-engine"):
            self.assertIn(name, pins)
        self.assertEqual(pins["wallet-engine"]["fork_branch"], "nanogram")

    def test_report_names_the_in_tree_library(self):
        config = {"areas": AREAS, "kept_in_tree": self.LIBS, "base_commit": "x"}
        text = sync.format_report("v2", config, "main", sync.MergeResult(tree="t"),
                                  ["third-party/kept/a.c", "Telegram/x.swift"], [])
        self.assertIn("kept: 1 file(s); upstream's vendoring, merged in place", text)

    def test_report_is_quiet_without_changes(self):
        config = {"areas": AREAS, "kept_in_tree": self.LIBS, "base_commit": "x"}
        text = sync.format_report("v2", config, "main", sync.MergeResult(tree="t"), ["Telegram/x.swift"], [])
        self.assertNotIn("kept:", text)

    def test_a_kept_library_needs_a_note(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"upstream_url": "u", "base_commit": "b", "branch": "main", "areas": AREAS,
                                        "pins": [], "kept_in_tree": [{"name": "x", "paths": ["x/"]}]}))
            with self.assertRaises(ValueError):
                sync.load_config(path)


class DryRun(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name).resolve()
        self.upstream, self.ours = root / "upstream", root / "ours"
        base = {"Telegram/App.swift": "one\ntwo\nthree\n", "Telegram/Other.swift": "x\n", "third-party/lib.txt": "lib\n"}
        for repo in (self.upstream, self.ours):
            repo.mkdir()
            g(repo, "init", "-q", "-b", "main")
            write(repo, base)
            commit_all(repo, "base", {"submodules/tgcalls": SHA_A})
        g(self.upstream, "tag", "v1")
        self.base = g(self.ours, "rev-parse", "HEAD")
        # Our work: edits the line upstream edits too, and adds a file.
        write(self.ours, {"Telegram/App.swift": "one\nTWO ours\nthree\n", "Telegram/Ours.swift": "ours\n"})
        commit_all(self.ours, "ours", {"submodules/tgcalls": SHA_A})
        # Upstream's next release.
        write(self.upstream, {"Telegram/App.swift": "one\ntwo upstream\nthree\n", "third-party/lib.txt": "lib2\n"})
        commit_all(self.upstream, "13.2", {"submodules/tgcalls": SHA_C})
        g(self.upstream, "tag", "v2")
        self.config = {"upstream_url": str(self.upstream), "base_commit": self.base, "base_label": "v1", "branch": "main",
                       "areas": AREAS, "pins": PINS}

    def tearDown(self):
        self.tmp.cleanup()

    def snapshot(self):
        return (g(self.ours, "for-each-ref"), g(self.ours, "count-objects", "-v"), g(self.ours, "status", "--porcelain"))

    def test_reports_the_conflict_the_clean_files_and_the_bumped_pin_without_touching_our_repo(self):
        before = self.snapshot()
        text, data = sync.run(self.ours, "v2", None, self.config, offline=True)
        self.assertEqual(data["conflicts"], ["Telegram/App.swift"])
        self.assertEqual(data["conflicts_by_area"], {"App": ["Telegram/App.swift"]})
        self.assertEqual(data["upstream_changed"], 3)  # App.swift, lib.txt and the bumped pin
        self.assertEqual([(p["name"], p["old"], p["new"]) for p in data["pins"]], [("tgcalls", SHA_A, SHA_C)])
        self.assertIn("1 conflicting file", text)
        self.assertIn("tgcalls (submodules/tgcalls)", text)
        self.assertEqual(self.snapshot(), before, "the dry run must not create refs, objects or changes in our repo")
        self.assertEqual(g(self.ours, "tag", "--list"), "")

    def test_clean_when_upstream_touches_other_files(self):
        write(self.ours, {"Telegram/App.swift": "one\ntwo\nthree\n"})
        commit_all(self.ours, "drop our edit of the contested line", {"submodules/tgcalls": SHA_A})
        text, data = sync.run(self.ours, "v2", None, self.config, offline=True)
        self.assertTrue(data["clean"])
        self.assertIn("Merge: clean", text)

    def test_unknown_tag_stops_with_a_message(self):
        with self.assertRaises(SystemExit):
            sync.run(self.ours, "v9", None, self.config, offline=True)

    def test_command_line_exit_status(self):
        config_file = Path(self.tmp.name) / "config.json"
        config_file.write_text(json.dumps(self.config))
        args = ["--tag", "v2", "--repo", str(self.ours), "--config", str(config_file), "--offline"]
        self.assertEqual(sync.main(args), 0)
        self.assertEqual(sync.main(args + ["--fail-on-conflict"]), 1)


class ShallowSource(unittest.TestCase):
    """The scratch repository borrows a shallow clone's objects: it needs the clone's shallow list too."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name).resolve()
        source = root / "source"
        source.mkdir()
        g(source, "init", "-q", "-b", "main")
        for n in range(3):
            write(source, {"f.txt": f"{n}\n"})
            commit_all(source, f"c{n}", {})
        self.clone = root / "clone"
        subprocess.run(["git", "clone", "-q", "--depth=1", source.as_uri(), str(self.clone)], check=True,
                       capture_output=True)
        self.head = g(self.clone, "rev-parse", "HEAD")
        self.root = root

    def tearDown(self):
        self.tmp.cleanup()

    def test_the_shallow_list_is_copied_so_history_walks_stop_at_the_boundary(self):
        self.assertTrue((self.clone / ".git" / "shallow").is_file())
        scratch = sync.make_scratch(self.clone, self.root / "scratch.git")
        self.assertEqual((scratch / "shallow").read_text(), (self.clone / ".git" / "shallow").read_text())
        self.assertEqual(g(scratch, "rev-list", self.head), self.head)

    def test_a_complete_source_gives_no_shallow_list(self):
        complete = self.root / "source"
        scratch = sync.make_scratch(complete, self.root / "scratch-complete.git")
        self.assertFalse((scratch / "shallow").exists())
        self.assertEqual(len(g(scratch, "rev-list", g(complete, "rev-parse", "HEAD")).splitlines()), 3)


if __name__ == "__main__":
    unittest.main()
