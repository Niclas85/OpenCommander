"""Check that documented desktop regressions stay linked to their test cases."""

import csv
import json
import re
import sys
from pathlib import Path


REGRESSION = r"REG-[A-Z]+-\d+"
CASE = r"[A-Z]+-\d+"
ENTRY = re.compile(rf"^(?:\| |### )({REGRESSION}) · ([^|]+)")
CASE_LIST = re.compile(rf"{CASE}(?:,\s*{CASE})*")
REGISTERS = ("cross-platform-regressions.md", "windows-regressions-from-macos.md")


def check(docs):
    with (docs / "windows-acceptance-cases.csv").open(
        encoding="utf-8-sig", newline=""
    ) as file:
        csv_rows = list(csv.DictReader(file, delimiter=";"))
    with (docs / "macos-acceptance-findings-for-windows.json").open(
        encoding="utf-8"
    ) as file:
        json_rows = json.load(file)["faelle"]

    csv_cases = {
        row["ID"]: set(re.findall(REGRESSION, row["Mac-Regressionen"]))
        for row in csv_rows
    }
    json_cases = {row["id"]: set(row.get("regressionen", [])) for row in json_rows}
    errors = []
    if len(csv_cases) != len(csv_rows):
        errors.append("Duplicate case ID in the CSV")
    if len(json_cases) != len(json_rows):
        errors.append("Duplicate case ID in the JSON")
    for case in sorted(csv_cases.keys() ^ json_cases.keys()):
        errors.append(f"{case}: case exists in only one export")
    for case in sorted(csv_cases.keys() & json_cases.keys()):
        csv_only = ", ".join(sorted(csv_cases[case] - json_cases[case]))
        json_only = ", ".join(sorted(json_cases[case] - csv_cases[case]))
        if csv_only:
            errors.append(f"{case}: missing from JSON: {csv_only}")
        if json_only:
            errors.append(f"{case}: missing from CSV: {json_only}")

    documented = set()
    for register in REGISTERS:
        for line in (docs / register).read_text(encoding="utf-8").splitlines():
            entry = ENTRY.match(line)
            if not entry:
                continue
            issue, detail = entry.groups()
            documented.add(issue)
            explicit_cases = detail.split(" · ", 1)[0].strip()
            if CASE_LIST.fullmatch(explicit_cases):
                for case in re.findall(CASE, explicit_cases):
                    if issue not in csv_cases.get(case, set()):
                        errors.append(f"{register}: {issue} is missing from case {case}")

    linked = set().union(*csv_cases.values())
    for issue in sorted(documented - linked):
        errors.append(f"{issue}: documented without a linked case")
    for issue in sorted(linked - documented):
        errors.append(f"{issue}: linked without a documented issue")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    count = sum(len(issues) for issues in csv_cases.values())
    print(f"{len(csv_cases)} cases, {len(documented)} regressions, {count} verified links")
    return 0


if __name__ == "__main__":
    sys.exit(check(Path(__file__).resolve().parents[1] / "docs"))
