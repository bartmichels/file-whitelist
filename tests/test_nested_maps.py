import os
import subprocess
import sys
import tempfile
import unittest

REPOSITORY_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def write_file(directory, relative_path, contents):
    full_path = os.path.join(directory, relative_path)
    os.makedirs(os.path.dirname(full_path), exist_ok=True)
    with open(full_path, "w") as opened:
        opened.write(contents)


def run_validator(directory, arguments=()):
    subprocess.run(["git", "init", "--quiet"], cwd=directory, check=True)
    subprocess.run(["git", "add", "-A"], cwd=directory,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    environment = dict(os.environ)
    environment["PYTHONPATH"] = REPOSITORY_ROOT
    return subprocess.run(
        [sys.executable, "-m", "filemap", "--root", directory] + list(arguments),
        env=environment,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        universal_newlines=True,
    )


class TheRootMapIsAnAllowList(unittest.TestCase):
    def test_a_listed_file_passes(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\njustfile\n")
            write_file(directory, "justfile", "check:\n")
            self.assertEqual(run_validator(directory).returncode, 0)

    def test_an_unlisted_file_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\n")
            write_file(directory, "stray.txt", "text\n")
            result = run_validator(directory)
            self.assertEqual(result.returncode, 1)
            self.assertIn("stray.txt: not allowed by the map", result.stdout)

    def test_the_map_must_list_itself(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", "justfile\n")
            write_file(directory, "justfile", "check:\n")
            result = run_validator(directory)
            self.assertEqual(result.returncode, 1)
            self.assertIn(".filemap: not allowed by the map", result.stdout)

    def test_a_directory_with_no_children_allows_nothing_inside_it(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\nsource/\n")
            write_file(directory, "source/module.py", "value = 1\n")
            result = run_validator(directory)
            self.assertEqual(result.returncode, 1)
            self.assertIn("source/module.py", result.stdout)

    def test_anything_below_accepts_a_whole_subtree(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\nbuild/\n  **\n")
            write_file(directory, "build/deep/nested/thing.bin", "payload\n")
            self.assertEqual(run_validator(directory).returncode, 0)


class NestedMapsOnlyRestrict(unittest.TestCase):
    def test_a_nested_map_can_restrict_further(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\nsource/\n  .filemap\n  *.py\n")
            write_file(directory, "source/.filemap", ".filemap\nallowed.py\n")
            write_file(directory, "source/allowed.py", "value = 1\n")
            write_file(directory, "source/rejected.py", "value = 1\n")
            result = run_validator(directory)
            self.assertEqual(result.returncode, 1)
            self.assertIn("source/rejected.py", result.stdout)
            self.assertNotIn("source/allowed.py", result.stdout)

    def test_a_nested_map_cannot_widen_what_the_parent_allows(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\nsource/\n  .filemap\n  *.py\n")
            write_file(directory, "source/.filemap", ".filemap\n*.py\nsneaked.txt\n")
            write_file(directory, "source/sneaked.txt", "text\n")
            result = run_validator(directory)
            self.assertEqual(result.returncode, 1)
            self.assertIn("source/sneaked.txt", result.stdout)

    def test_a_nested_map_applies_under_a_parent_that_allowed_the_whole_subtree(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\nsource/\n  **\n")
            write_file(directory, "source/.filemap", ".filemap\nallowed.py\n")
            write_file(directory, "source/rejected.py", "value = 1\n")
            result = run_validator(directory)
            self.assertEqual(result.returncode, 1)
            self.assertIn("source/rejected.py", result.stdout)

    def test_the_summary_counts_every_map_applied(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\nsource/\n  .filemap\n  *.py\n")
            write_file(directory, "source/.filemap", ".filemap\n*.py\n")
            write_file(directory, "source/module.py", "value = 1\n")
            result = run_validator(directory)
            self.assertEqual(result.returncode, 0)
            self.assertIn("2 maps", result.stderr)


class Reporting(unittest.TestCase):
    def test_a_missing_map_is_an_error_rather_than_a_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, "justfile", "check:\n")
            result = run_validator(directory)
            self.assertEqual(result.returncode, 2)
            self.assertIn("no map file", result.stderr)

    def test_a_malformed_map_is_an_error_rather_than_a_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", "tests/\n\t*.py\n")
            result = run_validator(directory)
            self.assertEqual(result.returncode, 2)
            self.assertIn("tabs are not allowed", result.stderr)

    def test_a_path_can_be_allowed_from_the_command_line(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\n")
            write_file(directory, "stray.txt", "text\n")
            result = run_validator(directory, ["--allow", "stray.txt"])
            self.assertEqual(result.returncode, 0)

    def test_quiet_suppresses_the_summary(self):
        with tempfile.TemporaryDirectory() as directory:
            write_file(directory, ".filemap", ".filemap\n")
            result = run_validator(directory, ["--quiet"])
            self.assertEqual(result.stderr, "")


if __name__ == "__main__":
    unittest.main()
