from __future__ import annotations

import os
import subprocess
import typing

from .parser import MapEntry, accepts_whole_subtree, entry_matches_name, parse_map

NOT_ALLOWED = "not allowed by the map"

ConstraintSet = typing.Tuple[MapEntry, ...]


class StructureViolation(typing.NamedTuple):
    path: str
    reason: str


class ValidationOutcome(typing.NamedTuple):
    violations: typing.List[StructureViolation]
    visited_count: int
    maps_applied: int


def list_repository_paths(root_directory: str) -> typing.List[str]:
    completed = subprocess.run(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
        cwd=root_directory,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    return sorted(
        entry.decode("utf-8") for entry in completed.stdout.split(b"\0") if entry)


def build_tree(paths: typing.Iterable[str]) -> dict:
    tree: dict = {}

    for path in paths:
        segments = [segment for segment in path.split("/") if segment]
        if not segments:
            continue

        current_level = tree
        for segment in segments[:-1]:
            existing = current_level.get(segment)
            if not isinstance(existing, dict):
                existing = {}
                current_level[segment] = existing
            current_level = existing

        current_level.setdefault(segments[-1], None)

    return tree


def find_matching_entry(entries: ConstraintSet, name: str,
                        is_directory: bool) -> typing.Optional[MapEntry]:
    for entry in entries:
        if entry.is_directory == is_directory and entry_matches_name(entry, name):
            return entry
    return None


def read_nested_map(root_directory: str, directory_path: str,
                    map_file_name: str) -> typing.Optional[ConstraintSet]:
    nested_map_path = os.path.join(root_directory, directory_path, map_file_name)
    if not os.path.isfile(nested_map_path):
        return None
    with open(nested_map_path, "r", encoding="utf-8") as opened:
        return parse_map(opened.read())


def validate_tree(tree: dict, constraint_sets: typing.List[ConstraintSet],
                  path_prefix: str, allowed_paths: typing.FrozenSet[str],
                  root_directory: str, map_file_name: str) -> ValidationOutcome:
    violations: typing.List[StructureViolation] = []
    visited_count = 0
    maps_applied = 0

    for name in sorted(tree):
        child = tree[name]
        is_directory = isinstance(child, dict)
        full_path = f"{path_prefix}/{name}" if path_prefix else name
        visited_count += 1

        if full_path in allowed_paths:
            continue

        matched_entries: typing.List[MapEntry] = []
        for entries in constraint_sets:
            matched_entry = find_matching_entry(entries, name, is_directory)
            if matched_entry is None:
                break
            matched_entries.append(matched_entry)

        if len(matched_entries) != len(constraint_sets):
            violations.append(StructureViolation(full_path, NOT_ALLOWED))
            continue

        if not is_directory:
            continue

        inherited_constraints = [
            matched_entry.children for matched_entry in matched_entries
            if not accepts_whole_subtree(matched_entry)]

        nested_entries = read_nested_map(root_directory, full_path, map_file_name)
        if nested_entries is not None:
            inherited_constraints.append(nested_entries)
            maps_applied += 1

        if not inherited_constraints:
            continue

        nested_outcome = validate_tree(
            child, inherited_constraints, full_path, allowed_paths,
            root_directory, map_file_name)
        violations.extend(nested_outcome.violations)
        visited_count += nested_outcome.visited_count
        maps_applied += nested_outcome.maps_applied

    return ValidationOutcome(violations, visited_count, maps_applied)


def validate(root_directory: str, map_text: str, map_file_name: str = ".filemap",
             allowed_paths: typing.FrozenSet[str] = frozenset()) -> ValidationOutcome:
    entries = parse_map(map_text)
    tree = build_tree(list_repository_paths(root_directory))
    outcome = validate_tree(
        tree, [entries], "", allowed_paths, root_directory, map_file_name)
    return ValidationOutcome(outcome.violations, outcome.visited_count,
                             outcome.maps_applied + 1)
