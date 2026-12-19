import unittest

from generate_swift import swift_schema


class SwiftSchemaTests(unittest.TestCase):
    def test_legacy_fields_keep_types_defaults_and_ids(self):
        text = (
            'table InstantPage {\n'
            '  isComplete:bool = false (id: 2);\n'
            '  noAnimatePaths:[int32] (id: 6);\n'
            '}\n'
        )
        expected = text.replace('isComplete:', 'is_complete:').replace('noAnimatePaths:', 'no_animate_paths:')
        self.assertEqual(swift_schema(text), expected)
        self.assertEqual(swift_schema(expected), expected)

    def test_new_fields_other_tables_and_comments_are_unchanged(self):
        text = (
            'table InstantPage {\n'
            '  // isComplete:bool (id: 2);\n'
            '  isComplete:bool (id: 9);\n'
            '  newName:bool (id: 2);\n'
            '}\n'
            'table Different {\n'
            '  isComplete:bool (id: 2);\n'
            '}\n'
        )
        self.assertEqual(swift_schema(text), text)
