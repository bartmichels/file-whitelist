import unittest

from filemap.parser import (
    MapError,
    accepts_whole_subtree,
    entry_matches_name,
    parse_map,
)


class Structure(unittest.TestCase):
    def test_a_flat_map_parses(self):
        entries = parse_map("justfile\naction.yml\n")
        self.assertEqual([entry.pattern for entry in entries], ["justfile", "action.yml"])
        self.assertEqual([entry.is_directory for entry in entries], [False, False])

    def test_a_trailing_slash_marks_a_directory(self):
        entries = parse_map("tests/\n")
        self.assertTrue(entries[0].is_directory)

    def test_children_are_nested(self):
        entries = parse_map("tests/\n  *.py\n")
        self.assertEqual(len(entries), 1)
        self.assertEqual([child.pattern for child in entries[0].children], ["*.py"])

    def test_nesting_goes_several_levels_deep(self):
        entries = parse_map(".github/\n  workflows/\n    *.yml\n")
        workflows = entries[0].children[0]
        self.assertEqual(workflows.pattern, "workflows")
        self.assertEqual([child.pattern for child in workflows.children], ["*.yml"])

    def test_siblings_after_a_nested_block_return_to_the_outer_level(self):
        entries = parse_map("tests/\n  *.py\njustfile\n")
        self.assertEqual([entry.pattern for entry in entries], ["tests", "justfile"])

    def test_blank_lines_are_ignored(self):
        entries = parse_map("tests/\n\n  *.py\n\n")
        self.assertEqual([child.pattern for child in entries[0].children], ["*.py"])


class Rejections(unittest.TestCase):
    def test_tabs_are_rejected(self):
        with self.assertRaises(MapError):
            parse_map("tests/\n\t*.py\n")

    def test_odd_indentation_is_rejected(self):
        with self.assertRaises(MapError):
            parse_map("tests/\n   *.py\n")

    def test_skipping_a_level_is_rejected(self):
        with self.assertRaises(MapError):
            parse_map("tests/\n    *.py\n")

    def test_a_slash_inside_a_name_is_rejected(self):
        with self.assertRaises(MapError):
            parse_map("tests/deep/\n")

    def test_a_colon_inside_a_name_is_rejected(self):
        with self.assertRaises(MapError):
            parse_map("tests:\n")

    def test_a_file_cannot_have_children(self):
        with self.assertRaises(MapError):
            parse_map("justfile\n  *.py\n")

    def test_anything_below_cannot_have_children(self):
        with self.assertRaises(MapError):
            parse_map("tests/\n  **\n    *.py\n")


class Matching(unittest.TestCase):
    def test_a_literal_matches_only_itself(self):
        entry = parse_map("justfile\n")[0]
        self.assertTrue(entry_matches_name(entry, "justfile"))
        self.assertFalse(entry_matches_name(entry, "justfile.bak"))

    def test_a_glob_matches_by_pattern(self):
        entry = parse_map("*.py\n")[0]
        self.assertTrue(entry_matches_name(entry, "module.py"))
        self.assertFalse(entry_matches_name(entry, "module.lean"))

    def test_a_question_mark_matches_one_character(self):
        entry = parse_map("v?.py\n")[0]
        self.assertTrue(entry_matches_name(entry, "v1.py"))
        self.assertFalse(entry_matches_name(entry, "v10.py"))

    def test_matching_is_case_sensitive(self):
        entry = parse_map("*.py\n")[0]
        self.assertFalse(entry_matches_name(entry, "MODULE.PY"))

    def test_anything_below_matches_any_name(self):
        entry = parse_map("**\n")[0]
        self.assertTrue(entry_matches_name(entry, "whatever"))

    def test_a_directory_whose_only_child_is_anything_below_accepts_its_subtree(self):
        entry = parse_map("build/\n  **\n")[0]
        self.assertTrue(accepts_whole_subtree(entry))

    def test_a_directory_with_named_children_does_not_accept_its_subtree(self):
        entry = parse_map("tests/\n  *.py\n")[0]
        self.assertFalse(accepts_whole_subtree(entry))


if __name__ == "__main__":
    unittest.main()
