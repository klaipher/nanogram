"""Exercise SwiftMath's real font cache with the OTF and math table shipped by the app."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]


class MathFontCacheTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("xcrun"), "Apple Core Text SDK required")
    def test_cached_sizes_preserve_the_bundled_math_glyphs(self):
        source = ROOT / "third-party/SwiftMath/Sources/MathBundle/MathFont.swift"
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory) / "Fonts.bundle"
            bundle.mkdir()
            for suffix in ("otf", "plist"):
                shutil.copy(ROOT / "submodules/TelegramUI/Resources/Fonts" / f"latinmodern-math.{suffix}", bundle)
            program = Path(directory) / "main.swift"
            program.write_text(source.read_text() + """
func swiftMathFontsBundle() -> Bundle? { Bundle(path: CommandLine.arguments[1]) }
let math = MathFont.latinModernFont
let font = math.ctFont(withSize: 17)
let raw = CTFontCreateWithGraphicsFont(math.cgFont(), 17, nil, nil)
precondition(CTFontGetGlyphCount(font) == CTFontGetGlyphCount(raw))
precondition(CTFontGetGlyphCount(font) > 1000)
precondition(CTFontGetSize(math.ctFont(withSize: 22)) == 22)
precondition(math.ctFont(withSize: 17) === font)
precondition(CTFontCopyPostScriptName(font) as String == "LatinModernMath-Regular")
""")
            result = subprocess.run(
                ["/usr/bin/xcrun", "--sdk", "macosx", "swift", "-warnings-as-errors", str(program), str(bundle)],
                text=True, capture_output=True, check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
