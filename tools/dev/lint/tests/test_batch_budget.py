"""Exercise batch limits with controlled disk readings and no Bazel invocation."""
from contextlib import redirect_stdout
import io
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import tglint


class BatchBudgetTests(unittest.TestCase):
    def batches(self, free, count):
        labels = [f"//p:T{i}" for i in range(count)]
        commands = []

        def run(command):
            commands.append(command[2:])
            return 0, ""

        with redirect_stdout(io.StringIO()):
            failed = tglint.run_tests(labels, free_gb=lambda: free[min(len(commands), len(free) - 1)],
                                      floor_gb=50, bin_dirs=lambda: [], run_command=run)
        self.assertEqual(failed, [])
        self.assertEqual([label for batch in commands for label in batch], labels)
        return [len(command) for command in commands]

    def test_sizes_step_in_four_worker_rounds(self):
        self.assertEqual(self.batches([29], 17), [8, 8, 1])
        self.assertEqual(self.batches([30], 17), [12, 5])
        self.assertEqual(self.batches([36], 17), [16, 1])
        self.assertEqual(self.batches([38], 84), [16, 16, 16, 16, 16, 4])

    def test_shrink_and_grow_without_losing_or_repeating_a_label(self):
        self.assertEqual(self.batches([38, 26, 31, 42], 50), [16, 8, 12, 14])

    def test_large_push_with_just_enough_for_soft_floor_is_bounded(self):
        self.assertEqual(self.batches([50], 84), [24, 24, 24, 12])
        self.assertEqual(self.batches([200], 84), [84])
