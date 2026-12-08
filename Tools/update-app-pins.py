#!/usr/bin/env python3
"""Update the ScaleMule iOS revision in one or more Xcode projects."""
import argparse
from pathlib import Path
import re
import sys

REFERENCE = re.compile(r'isa\s*=\s*XCRemoteSwiftPackageReference;[^}]*?\brequirement\s*=\s*\{[^}]*\}', re.S)
SCALEMULE = re.compile(r'repositoryURL\s*=\s*"?(?:https://github\.com/|git@github\.com:)scalemule/ios(?:\.git)?/?"?\s*;')
REVISION = re.compile(r'(\brevision\s*=\s*)("?)([0-9a-fA-F]{40})\2(\s*;)')


def replacement(project, revision):
    path = project / "project.pbxproj"
    original = path.read_text()
    matches = [ref for ref in REFERENCE.finditer(original) if SCALEMULE.search(ref.group())]
    if len(matches) != 1:
        raise ValueError(f"{project}: expected one remote scalemule/ios reference, found {len(matches)}")
    ref = matches[0]
    value = REVISION.search(ref.group())
    if not value or not re.search(r'\bkind\s*=\s*revision\s*;', ref.group()):
        raise ValueError(f"{project}: the ScaleMule reference must use a full revision pin")
    start, end = value.span(3)
    updated = original[:ref.start() + start] + revision + original[ref.start() + end:]
    return path, original, updated


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--revision", required=True, help="full published ScaleMule iOS commit")
    parser.add_argument("--check", action="store_true", help="check all pins without writing")
    parser.add_argument("projects", nargs="+", type=Path, metavar="APP.xcodeproj")
    args = parser.parse_args()
    if not re.fullmatch(r'[0-9a-fA-F]{40}', args.revision):
        parser.error("expected a 40-character hexadecimal revision")
    try:
        changes = [replacement(project, args.revision.lower()) for project in dict.fromkeys(args.projects)]
    except (OSError, ValueError) as error:
        parser.exit(2, str(error) + "\n")
    stale = False
    for path, original, updated in changes:
        if original == updated:
            print(f"Current  {path.parent}")
        elif args.check:
            print(f"Behind   {path.parent}")
            stale = True
        else:
            path.write_text(updated)
            print(f"Updated  {path.parent}")
    return int(stale)


if __name__ == "__main__":
    sys.exit(main())
