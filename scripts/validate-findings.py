"""Validates a findings.json against schemas/findings.v1.schema.json.

Usage: python3 -I validate-findings.py SCHEMA FILE

Exits 0 when FILE is valid, 1 with the reasons on stdout when it isn't. Beyond the schema, it
checks what JSON Schema can't say: that finding IDs are unique, and that each finding's lines
are in order. Needs the packages in findings-requirements.txt.
"""

import json
import sys

from jsonschema import Draft202012Validator


def problems(schema, data):
    validator = Draft202012Validator(schema, format_checker=Draft202012Validator.FORMAT_CHECKER)
    for error in sorted(validator.iter_errors(data), key=lambda e: list(e.absolute_path)):
        where = "/".join(str(p) for p in error.absolute_path) or "(top level)"
        yield f"{where}: {error.message}"
    findings = data.get("findings") if isinstance(data, dict) else None
    if not isinstance(findings, list):
        return
    seen = set()
    for i, finding in enumerate(findings):
        if not isinstance(finding, dict):
            continue
        fid = finding.get("id")
        if isinstance(fid, str):
            if fid in seen:
                yield f"findings/{i}/id: {fid} is used by more than one finding"
            seen.add(fid)
        lines = finding.get("lines")
        if (isinstance(lines, list) and len(lines) == 2
                and all(isinstance(n, int) for n in lines) and lines[0] > lines[1]):
            yield f"findings/{i}/lines: starts at {lines[0]}, after it ends at {lines[1]}"


def main():
    if len(sys.argv) != 3:
        print(__doc__.strip().splitlines()[2])
        return 2
    with open(sys.argv[1], encoding="utf-8") as f:
        schema = json.load(f)
    Draft202012Validator.check_schema(schema)
    try:
        with open(sys.argv[2], encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError) as e:
        print(f"not readable as JSON: {e}")
        return 1
    found = list(problems(schema, data))
    for p in found:
        print(p)
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
