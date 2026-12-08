"""Check desktop regression links and that acceptance exports agree."""

from collections import Counter
import csv
import hashlib
import json
import re
import sys
from pathlib import Path


REGRESSION = r"REG-[A-Z]+-\d+"
CASE = r"[A-Z]+-\d+"
ENTRY = re.compile(rf"^(?:\| |### )({REGRESSION}) · ([^|]+)")
CASE_LIST = re.compile(rf"{CASE}(?:,\s*{CASE})*")
REGISTERS = ("cross-platform-regressions.md", "windows-regressions-from-macos.md")
CSV_STATUS = {
    "native_verified": "Nativ belegt",
    "partial": "Teilweise belegt",
    "environment_required": "Umgebung erforderlich",
    "scope_excluded": "Ausgenommen",
}


def check_acceptance(docs, csv_rows, findings, errors):
    ledger_bytes = (docs / "mac-linux-acceptance-ledger-2026-10-18.json").read_bytes()
    ledger = json.loads(ledger_bytes)
    excluded = ledger.get("excluded_cases", [])
    all_rows = ledger["cases"] + excluded
    cases = {row["id"]: row for row in all_rows}
    excluded_ids = {row["id"] for row in excluded}
    if len(cases) != len(all_rows):
        errors.append("Duplicate case ID in the macOS ledger")
    exported = {row["id"]: row for row in findings["faelle"]}
    csv_status = {row["ID"]: row["macOS-Stand"] for row in csv_rows}
    if cases.keys() != exported.keys() or cases.keys() != csv_status.keys():
        errors.append("macOS ledger and Windows exports have different case IDs")

    counts = Counter()
    for case, row in cases.items():
        status = row["status"]
        if case not in excluded_ids:
            counts[status] += 1
        if (case in excluded_ids) != (status == "scope_excluded"):
            errors.append(f"{case}: macOS exclusion does not match its ledger status")
        if status not in CSV_STATUS:
            errors.append(f"{case}: unknown macOS status {status}")
        if any(not isinstance(ref, str) or len(ref.strip()) < 2 for ref in row["evidence"]):
            errors.append(f"{case}: malformed macOS evidence reference")
        if case in exported:
            if (exported[case]["macos_status"] != status
                    or csv_status.get(case) != CSV_STATUS.get(status)):
                errors.append(f"{case}: macOS status differs in the Windows exports")
            if exported[case]["belegverweise_anzahl"] != len(row["evidence"]):
                errors.append(f"{case}: Windows evidence count differs from the macOS ledger")
    windows_counts = {key: value for key, value in findings["statuszahlen"].items() if value}
    if windows_counts != counts or findings["abnahme_abgeschlossen"] != ledger["complete"]:
        errors.append("Windows acceptance totals differ from the macOS ledger")

    parity_path = docs.parent / "ios" / "MAC-LINUX-PARITY.json"
    if parity_path.is_file():
        parity = json.loads(parity_path.read_bytes())["current_acceptance"]
        parity_counts = {key: value for key, value in parity["counts"].items() if value}
        if parity_counts != counts or parity["complete_parity"] != ledger["complete"]:
            errors.append("Mac parity summary totals differ from the macOS ledger")

    audit_path = docs / "mac-open-case-requirements-audit.json"
    if not audit_path.is_file():
        return
    audit = json.loads(audit_path.read_bytes())
    if audit["ledger_sha256"] != hashlib.sha256(ledger_bytes).hexdigest():
        errors.append("The open-case audit refers to a different macOS ledger revision")
    audit_counts = {key: value for key, value in audit["counts"].items() if value}
    if audit_counts != counts or audit["complete"] != ledger["complete"]:
        errors.append("Open-case audit totals differ from the macOS ledger")
    open_cases = {row["id"]: row for row in audit["open_cases"]}
    expected = {row["id"] for row in ledger["cases"] if row["status"] != "native_verified"}
    if {row["id"] for row in audit.get("excluded_cases", [])} != excluded_ids:
        errors.append("Open-case audit exclusions differ from the macOS ledger")
    if open_cases.keys() != expected or len(open_cases) != len(audit["open_cases"]):
        errors.append("Open-case audit does not contain exactly the outstanding macOS cases")
    for case in sorted(open_cases.keys() & expected):
        row = open_cases[case]
        if row["status"] != cases[case]["status"] or row["full_case_complete"]:
            errors.append(f"{case}: status differs in the open-case audit")
        if row["existing_evidence"] != cases[case]["evidence"]:
            errors.append(f"{case}: evidence references differ in the open-case audit")


def check(docs):
    with (docs / "windows-acceptance-cases.csv").open(
        encoding="utf-8-sig", newline=""
    ) as file:
        csv_rows = list(csv.DictReader(file, delimiter=";"))
    with (docs / "macos-acceptance-findings-for-windows.json").open(
        encoding="utf-8"
    ) as file:
        findings = json.load(file)
    json_rows = findings["faelle"]

    csv_cases = {
        row["ID"]: set(re.findall(REGRESSION, row["Mac-Regressionen"]))
        for row in csv_rows
    }
    json_cases = {row["id"]: set(row.get("regressionen", [])) for row in json_rows}
    errors = []
    check_acceptance(docs, csv_rows, findings, errors)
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
