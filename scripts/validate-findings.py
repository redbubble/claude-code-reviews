"""Validates a findings.json against schemas/findings.v2.schema.json.

Usage: python3 -I validate-findings.py SCHEMA FILE

Exits 0 when FILE is valid, 1 with the reasons on stdout when it isn't. Beyond the schema, it
checks what JSON Schema can't say: that finding IDs are unique, that each finding's lines are
in order, that an inline finding names its lines, that one with no file is in the summary with
no lines and side new, and that each finding's head_sha is the
record's. Needs the packages in findings-requirements.txt.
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
    head_sha = data.get("head_sha")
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
        if finding.get("location") == "inline" and "lines" in finding and lines is None:
            yield f"findings/{i}/lines: an inline finding names its lines"
        if "file" in finding and finding["file"] is None and (
                finding.get("location"), finding.get("side"), lines) != ("summary", "new", None):
            yield f"findings/{i}/file: a finding with no file is in the summary, with side new and no lines"
        if (isinstance(head_sha, str) and isinstance(finding.get("head_sha"), str)
                and finding["head_sha"] != head_sha):
            yield f"findings/{i}/head_sha: isn't the record's head_sha"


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
