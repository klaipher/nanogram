import ast
import unittest
from pathlib import Path


class LegacyPNGResourcesTests(unittest.TestCase):
    def test_only_non_eight_bit_pngs_are_copied_directly(self):
        package = Path(__file__).resolve().parents[3] / "submodules/LegacyComponents"
        manifest = ast.parse((package / "BUILD").read_text(encoding="utf-8"))
        declared = [
            ast.literal_eval(node.value)
            for node in manifest.body
            if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)
            and node.targets[0].id == "PACKED_PNGS"
        ]
        self.assertEqual(len(declared), 1)
        packed = []
        for image in (package / "Resources/LegacyComponentsResources.bundle").glob("*.png"):
            with image.open("rb") as source:
                header = source.read(25)
            self.assertEqual(header[:16], b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR", image.name)
            self.assertEqual(len(header), 25, image.name)
            if header[24] != 8:
                packed.append(image.relative_to(package).as_posix())
        self.assertCountEqual(declared[0], packed)


if __name__ == "__main__":
    unittest.main()
