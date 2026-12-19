"""Regression checks for UI paths compiled outside the focused test targets."""
import unittest
from pathlib import Path

COMPONENTS = Path(__file__).resolve().parents[3] / "submodules/TelegramUI/Components"


class PreviewLayerTests(unittest.TestCase):
    def test_diamond_hdr_and_sdr_use_the_current_layer_contract(self):
        source = (COMPONENTS / "Premium/PremiumDiamondComponent/Sources/InteractiveDiamond/InteractiveDiamondLayer.swift").read_text()
        method = source.split("private func updateDynamicRange(", 1)[1].split("func update(context:", 1)[0]
        self.assertNotIn("wantsExtendedDynamicRangeContent", method)
        self.assertIn("self.contentsHeadroom = highDynamicRange ? 2.2 : 1.0", method)
        self.assertIn("self.preferredDynamicRange = highDynamicRange ? .high : .standard", method)

    def test_only_loaded_placeholder_view_is_hidden_synchronously(self):
        source = (COMPONENTS / "RankChatPreviewItem/Sources/RankChatPreviewItem.swift").read_text()
        node = source.split("final class RankChatPreviewItemNode:", 1)[1]
        self.assertIn("super.init(layerBacked: false)", node)
        self.assertNotIn("self.accessibilityElementsHidden =", node)
        method = node.split("override func didLoad()", 1)[1].split("\n    }", 1)[0]
        self.assertIn("super.didLoad()", method)
        self.assertIn("let preview = self.view", method)
        self.assertRegex(method, r"MainActor\.assumeIsolated\s*\{\s*preview\.accessibilityElementsHidden = true")
        self.assertNotIn(".async", method)
