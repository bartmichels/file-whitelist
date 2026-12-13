from __future__ import annotations

import os
import sys
import typing

from .parser import MapError
from .validator import validate


def main(argv: typing.List[str]) -> int:
    root_directory = "."
    map_file_name = ".filemap"
    quiet_mode = False
    allowed_paths: typing.List[str] = []

    argument_index = 0
    while argument_index < len(argv):
        argument = argv[argument_index]
        has_value = argument_index + 1 < len(argv)

        if argument == "--root" and has_value:
            root_directory = argv[argument_index + 1]
            argument_index += 2
        elif argument == "--map" and has_value:
            map_file_name = argv[argument_index + 1]
            argument_index += 2
        elif argument == "--allow" and has_value:
            allowed_paths.append(argv[argument_index + 1])
            argument_index += 2
        elif argument == "--quiet":
            quiet_mode = True
            argument_index += 1
        else:
            print(f"unrecognised argument {argument}", file=sys.stderr)
            return 2

    map_path = os.path.join(root_directory, map_file_name)
    try:
        with open(map_path, "r", encoding="utf-8") as opened:
            map_text = opened.read()
    except FileNotFoundError:
        print(f"no map file at {map_path}", file=sys.stderr)
        return 2

    try:
        outcome = validate(
            root_directory, map_text, map_file_name, frozenset(allowed_paths))
    except MapError as error:
        print(f"{map_path}: {error}", file=sys.stderr)
        return 2

    for violation in outcome.violations:
        print(f"{violation.path}: {violation.reason}")

    if not quiet_mode:
        print(f"checked {outcome.visited_count} entries against"
              f" {outcome.maps_applied} maps, {len(outcome.violations)} not allowed",
              file=sys.stderr)

    return 1 if outcome.violations else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
