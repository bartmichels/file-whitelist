from __future__ import annotations

import fnmatch
import typing

INDENTATION_WIDTH = 2
ANYTHING_BELOW = "**"


class MapError(Exception):
    pass


class MapEntry(typing.NamedTuple):
    pattern: str
    is_directory: bool
    line_number: int
    children: typing.Tuple["MapEntry", ...]


class ParsedLine(typing.NamedTuple):
    depth: int
    pattern: str
    is_directory: bool
    line_number: int


def parse_line(line_text: str, line_number: int) -> ParsedLine:
    if "\t" in line_text:
        raise MapError(f"line {line_number}: tabs are not allowed")

    indentation_width = len(line_text) - len(line_text.lstrip(" "))
    if indentation_width % INDENTATION_WIDTH != 0:
        raise MapError(
            f"line {line_number}: indentation must be a multiple of {INDENTATION_WIDTH} spaces")

    entry_text = line_text.strip()
    is_directory = entry_text.endswith("/")
    pattern = entry_text[:-1] if is_directory else entry_text

    if not pattern:
        raise MapError(f"line {line_number}: entry has no name")
    if "/" in pattern:
        raise MapError(f"line {line_number}: a name may not contain a slash")
    if ":" in pattern:
        raise MapError(
            f"line {line_number}: a name may not contain a colon;"
            " entries are plain names, not mapping keys")

    return ParsedLine(indentation_width // INDENTATION_WIDTH, pattern, is_directory, line_number)


def parse_lines(map_text: str) -> typing.List[ParsedLine]:
    parsed_lines: typing.List[ParsedLine] = []
    previous_depth = -1

    for line_offset, line_text in enumerate(map_text.split("\n")):
        if not line_text.strip():
            continue

        parsed_line = parse_line(line_text, line_offset + 1)
        if parsed_line.depth > previous_depth + 1:
            raise MapError(
                f"line {parsed_line.line_number}:"
                " indented more than one level deeper than the entry above")

        parsed_lines.append(parsed_line)
        previous_depth = parsed_line.depth

    return parsed_lines


def build_entries(parsed_lines: typing.List[ParsedLine], start_index: int,
                  depth: int) -> typing.Tuple[typing.Tuple[MapEntry, ...], int]:
    entries: typing.List[MapEntry] = []
    index = start_index

    while index < len(parsed_lines) and parsed_lines[index].depth == depth:
        parsed_line = parsed_lines[index]
        children, index = build_entries(parsed_lines, index + 1, depth + 1)

        if children:
            if not parsed_line.is_directory:
                raise MapError(
                    f"line {children[0].line_number}:"
                    f" {parsed_line.pattern} is a file and cannot have children")
            if parsed_line.pattern == ANYTHING_BELOW:
                raise MapError(
                    f"line {children[0].line_number}: {ANYTHING_BELOW} cannot have children")

        entries.append(
            MapEntry(parsed_line.pattern, parsed_line.is_directory,
                     parsed_line.line_number, children))

    return tuple(entries), index


def parse_map(map_text: str) -> typing.Tuple[MapEntry, ...]:
    parsed_lines = parse_lines(map_text)
    entries, _ = build_entries(parsed_lines, 0, 0)
    return entries


def entry_matches_name(entry: MapEntry, name: str) -> bool:
    if entry.pattern == ANYTHING_BELOW:
        return True
    return fnmatch.fnmatchcase(name, entry.pattern)


def accepts_whole_subtree(entry: MapEntry) -> bool:
    return len(entry.children) == 1 and entry.children[0].pattern == ANYTHING_BELOW
