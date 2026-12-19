"""Check single-entry extraction with the same minizip features as the iOS build."""
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[3]
ZIP = ROOT / "third-party/ZipArchive"


@unittest.skipUnless(shutil.which("xcrun"), "macOS SDK required")
class SingleEntryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        directory = tempfile.TemporaryDirectory()
        cls.addClassCleanup(directory.cleanup)
        cls.folder = Path(directory.name)
        cls.executable = cls.folder / "extract"
        source = cls.folder / "main.m"
        source.write_text("""
#import <Foundation/Foundation.h>
#import <ZipArchive/ZipArchive.h>

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 4) return 2;
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        return [SSZipArchive extractFileFromArchiveAtPath:args[1] filePath:args[2] toPath:args[3]] ? 0 : 1;
    }
}
""")
        subprocess.run([
            "/usr/bin/xcrun", "--sdk", "macosx", "clang", "-Werror", "-fobjc-arc", "-fblocks",
            "-ISources", "-IPublicHeaders", "-DHAVE_ARC4RANDOM_BUF", "-DHAVE_INTTYPES_H",
            "-DHAVE_PKCRYPT", "-DHAVE_STDINT_H", "-DHAVE_WZAES", "-DHAVE_ZLIB", "-DZLIB_COMPAT",
            "Sources/SSZipArchive.m", source, *sorted((ZIP / "Sources/minizip").glob("*.c")),
            "-framework", "Foundation", "-framework", "Security", "-lz", "-o", cls.executable,
        ], cwd=ZIP, check=True)
        cls.archive = cls.folder / "input.zip"
        with zipfile.ZipFile(cls.archive, "w") as archive:
            archive.writestr("file.txt", b"value in ordinary file")
            archive.writestr("dir/", b"")
            link = zipfile.ZipInfo("link")
            link.create_system = 3
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(link, b"file.txt")
            archive.writestr("empty", b"")

    def extract(self, entry, destination, *, archive=None):
        return subprocess.run([self.executable, archive or self.archive, entry, destination], check=False).returncode

    def test_regular_and_empty_files(self):
        for entry, expected in [("file.txt", b"value in ordinary file"), ("empty", b"")]:
            with self.subTest(entry=entry):
                path = self.folder / entry
                self.assertEqual(self.extract(entry, path), 0)
                self.assertEqual(path.read_bytes(), expected)

    def test_directory_link_and_missing_entry_never_report_success(self):
        for index, name in enumerate(["dir", "dir/", "link", "absent"]):
            with self.subTest(entry=name):
                target = self.folder / f"invalid-{index}"
                self.assertEqual(self.extract(name, target), 1)
                self.assertFalse(target.exists())

    def test_existing_destination_is_never_overwritten(self):
        target = self.folder / "existing"
        target.write_bytes(b"original")
        self.assertEqual(self.extract("file.txt", target), 1)
        self.assertEqual(target.read_bytes(), b"original")

    def test_failed_checksum_removes_partial_output(self):
        archive = self.folder / "checksum.zip"
        contents = self.archive.read_bytes()
        self.assertEqual(contents.count(b"value in ordinary file"), 1)
        archive.write_bytes(contents.replace(b"value in ordinary file", b"Value in ordinary file"))
        destination = self.folder / "partial"
        self.assertEqual(self.extract("file.txt", destination, archive=archive), 1)
        self.assertFalse(destination.exists())
