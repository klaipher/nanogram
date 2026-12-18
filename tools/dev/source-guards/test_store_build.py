"""Keep the store variant free of payment queue observers, requests and receipt access."""
from pathlib import Path
import re
import unittest

SOURCES = Path(__file__).resolve().parents[3] / "submodules/InAppPurchaseManager/Sources"


class StoreBuildTests(unittest.TestCase):
    def test_store_manager_does_not_link_the_purchase_pipeline(self):
        enabled_only = []
        violations = []
        for source in SOURCES.glob("*.swift"):
            for number, line in enumerate(source.read_text().splitlines(), 1):
                directive = line.strip()
                if directive.startswith("#if "):
                    enabled_only.append(directive == "#if NANOGRAM_PURCHASES_ENABLED")
                elif directive == "#endif":
                    enabled_only.pop()
                elif directive.startswith(("#else", "#elseif")):
                    enabled_only[-1] = False
                elif not any(enabled_only) and not directive.startswith("//"):
                    if re.search(r"\b(import StoreKit|SKPaymentQueue|SKProductsRequest|SKMutablePayment|appStoreReceiptURL)\b", line):
                        violations.append(f"{source.name}:{number}")
            self.assertEqual(enabled_only, [])
        self.assertEqual(violations, [])
