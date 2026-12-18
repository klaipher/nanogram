import io
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from ui_timing import summarize


class UITimingTests(unittest.TestCase):
    def test_weight_by_observation_time_not_line_count(self):
        lines = [
            "UIClock shared intervals=60 activeS=5.00 late=1 gapMsPerS=20.00 maxGapMs=45.00 batches5ms=1 maxBatchMs=9.00 peakClients=7 preferred=60 reduced=0",
            "UIClock shared intervals=120 activeS=15.00 late=0 gapMsPerS=0.00 maxGapMs=17.00 batches5ms=0 maxBatchMs=2.00 peakClients=2 lowPower=0 thermal=0",
            "UIHitch MetricKit trackedS=3.00 hitchMs=9.00 msPerS=3.00",
            "UIHitch MetricKit trackedS=1.00 hitchMs=7.00 msPerS=7.00"
        ]
        report = summarize(io.BytesIO(chr(10).join(lines).encode()))
        self.assertEqual(report["clock"]["gapMsPerS"], 5.0)
        self.assertEqual(report["clock"]["maxBatchMs"], 9.0)
        self.assertEqual(report["clock"]["peakClients"], 7)
        self.assertEqual(report["system"]["msPerS"], 4.0)

    def test_no_content_or_unknown_units_in_summary(self):
        report = summarize(io.BytesIO(b"private text\nUIHitch MetricKit MX ratio=0.04 scrollRatio=9\nUIClock shared intervals=30\nUIHitch MetricKit trackedS=NaN hitchMs=2 msPerS=4\n"))
        self.assertEqual(report, {"mx": {"reports": 1, "meanRawRatio": 0.04}})

    def test_invalid_and_oversized_lines(self):
        data = b"X" * 10000 + b"UIHitch MetricKit trackedS=1 hitchMs=10 msPerS=10\n"
        data += b"UIHitch MetricKit trackedS=0 hitchMs=0 msPerS=0\n"
        self.assertEqual(summarize(io.BytesIO(data)), {})
