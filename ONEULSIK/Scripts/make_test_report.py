"""run_tests.sh가 남긴 결과(JSON Lines)로 TestReports/*.md 보고서를 만든다."""
import argparse
import json
from collections import Counter, OrderedDict
from pathlib import Path

SUITES = OrderedDict([
    ("meals", "식사"),
    ("grounding", "파싱"),
    ("normalization", "정규화"),
    ("search", "검색"),
    ("plausibility", "타당성"),
])


UNRECORDED = "보고서 기록 없는 테스트"


def read_json(path):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return None


def actual_counts(summary):
    """xcresult 요약의 실제 실행 수(인자마다 하나로 셈). 읽지 못하면 None."""
    devices = (summary or {}).get("devicesAndConfigurations") or []
    if not devices:
        return None
    total = lambda key: sum(device.get(key, 0) for device in devices)
    return {"통과": total("passedTests") + total("expectedFailures"), "실패": total("failedTests"), "건너뜀": total("skippedTests")}


def executed_tests(tests):
    """xcresult 테스트 목록에서 돈 테스트만 {함수: {suite, name, parameterized, runs: [(인자, 결과)]}}로 읽는다."""
    found = OrderedDict()

    def walk(node, suite):
        kind = node.get("nodeType")
        if kind == "Test Suite":
            suite = node["name"]
        if kind == "Test Case":
            arguments = [child for child in node.get("children", []) if child.get("nodeType") == "Arguments"]
            runs = [(run["name"] if arguments else "", "실패" if run.get("result") == "Failed" else "통과")
                    for run in arguments or [node] if run.get("result") != "Skipped"]
            if runs:
                found[node.get("nodeIdentifier", node["name"])] = {
                    "suite": suite, "name": node["name"], "parameterized": bool(arguments), "runs": runs}
            return
        for child in node.get("children", []):
            walk(child, suite)

    for node in (tests or {}).get("testNodes", []):
        walk(node, "")
    return found


def cell(value):
    return str(value).replace("|", "\\|").replace("\n", " ")


def case_input(suite, case):
    if suite == "normalization":
        return case.get("alias") or f"{case.get('a')} / {case.get('b')}"
    if suite == "search":
        return case["query"]
    if suite == "plausibility":
        return f"{case['food']} 1{case['unit']} = {case['amount']}{case['amountUnit']}"
    return case["input"]


def main():
    parser = argparse.ArgumentParser()
    for name in ["cases", "results", "log", "output", "started", "branch", "commit", "dirty", "simulator", "exit-code",
                 "summary", "tests", "elapsed", "load"]:
        parser.add_argument(f"--{name}", required=True)
    args = parser.parse_args()

    cases = json.loads(Path(args.cases).read_text())
    records = {}
    for line in Path(args.results).read_text().splitlines():
        if line.strip():
            record = json.loads(line)
            records[(record["suite"], record["id"])] = record

    rows = []
    for key, suite in SUITES.items():
        for case in cases.get(key, []):
            record = records.get((suite, case["id"]))
            rows.append((suite, case, record, case_input(key, case)))

    # 케이스 파일에 없는 검사(화면 문구, 합계 계산 등)는 기록된 결과를 그대로 "기타 검사"로 붙인다.
    known = {(suite, case["id"]) for suite, case, _, _ in rows}
    extras = [record for key, record in records.items() if key not in known]
    for record in extras:
        rows.append((record["suite"], {"id": record["id"]}, record, record["input"]))

    # 합계는 테스트 수로 센다(#93). 인자가 있는 테스트는 인자마다 하나, 그 밖에는 기록을 여러 줄 남겨도 함수 하나다.
    executed = executed_tests(read_json(args.tests))
    actual = actual_counts(read_json(args.summary))
    units = OrderedDict()
    records_per_suite = Counter()
    failure_groups = OrderedDict()
    for suite, case, record, _ in rows:
        status = "실행 불가" if record is None else ("통과" if record["passed"] else "실패")
        test = record.get("test") if record else None
        single = test in executed and not executed[test]["parameterized"]
        unit = units.setdefault((test,) if single else (suite, case["id"]), {"suite": suite, "test": test, "status": status})
        if status == "실패":
            unit["status"] = status
        records_per_suite[suite] += record is not None
        if record and not record["passed"]:
            for kind in record["failureTypes"]:
                failure_groups.setdefault(kind, []).append(f"{case['id']} {record['input']}")

    # report()를 쓰지 않는 테스트는 xcresult 결과로 붙인다.
    recorded = {unit["test"] for unit in units.values()}
    unrecorded = [(test, info) for test, info in executed.items() if test not in recorded]
    for test, info in unrecorded:
        for index, (_, status) in enumerate(info["runs"]):
            units[(test, index)] = {"suite": UNRECORDED, "test": test, "status": status}

    counts = Counter(unit["status"] for unit in units.values())
    per_suite = OrderedDict((suite, Counter()) for suite in SUITES.values())
    for unit in units.values():
        per_suite.setdefault(unit["suite"], Counter())[unit["status"]] += 1
    for suite in records_per_suite:
        per_suite.setdefault(suite, Counter())

    # 보고서 합계와 xcodebuild가 실제로 돌린 수를 비교하고, 다르면 어느 테스트가 다른지 적는다.
    in_report = {}
    for unit in units.values():
        if unit["test"]:
            in_report.setdefault(unit["test"], Counter())[unit["status"]] += 1
    warnings = []
    if actual is None or not executed:
        warnings.append("xcresult에서 실제 테스트 수를 읽지 못해 합계를 확인하지 못했습니다.")
    else:
        for status in ["통과", "실패"]:
            if counts[status] != actual[status]:
                warnings.append(f"{status} 수가 다릅니다: 보고서 {counts[status]}개, xcodebuild {actual[status]}개")
        for test, info in executed.items():
            ran, shown = Counter(status for _, status in info["runs"]), in_report[test]
            if any(ran[status] != shown[status] for status in ["통과", "실패"]):
                warnings.append(f"`{test}`: 보고서 통과 {shown['통과']}·실패 {shown['실패']}, xcodebuild 통과 {ran['통과']}·실패 {ran['실패']}")
        for test in in_report:
            if test not in executed:
                warnings.append(f"`{test}`: 보고서 기록은 있는데 xcresult에 없음")
        if counts["실행 불가"]:
            warnings.append(f"케이스 파일에 있는데 돌지 않은 케이스 {counts['실행 불가']}개")

    lines = [
        f"# 테스트 결과 {Path(args.output).stem}",
        "",
        f"- 실행 시각: {args.started}",
        f"- 브랜치: `{args.branch}`",
        f"- 커밋: `{args.commit}`" + (" (커밋되지 않은 변경 있음)" if args.dirty == "yes" else ""),
        f"- 시뮬레이터: {args.simulator}",
        f"- xcodebuild 종료 코드: {args.exit_code}",
        f"- 걸린 시간: {args.elapsed}초(빌드 포함), load average(1·5·15분): {args.load}",
        "",
        "## 요약",
        "",
        "| 구분 | 테스트 | 통과 | 실패 | 실행 불가 | 검사 기록 |",
        "|---|---:|---:|---:|---:|---:|",
        f"| **합계** | {len(units)} | {counts['통과']} | {counts['실패']} | {counts['실행 불가']} | {sum(records_per_suite.values())} |",
    ]
    for suite, value in per_suite.items():
        total = sum(value.values())
        if total:
            lines.append(f"| {suite} | {total} | {value['통과']} | {value['실패']} | {value['실행 불가']} | {records_per_suite[suite]} |")
    lines += ["", "테스트는 xcodebuild와 같은 방식(인자마다 하나)으로 세고, 검사 기록은 테스트가 남긴 아래 표의 줄 수다(한 테스트가 여러 줄을 남기기도 함)."]

    lines += ["", "### 테스트 개수 확인", ""]
    if actual:
        lines += [
            "| 기준 | 실행 | 통과 | 실패 | 건너뜀 |",
            "|---|---:|---:|---:|---:|",
            f"| 보고서 합계 | {counts['통과'] + counts['실패']} | {counts['통과']} | {counts['실패']} | |",
            f"| xcodebuild 실제(xcresult) | {actual['통과'] + actual['실패']} | {actual['통과']} | {actual['실패']} | {actual['건너뜀']} |",
            "",
        ]
    lines += ["⚠️ **경고: 보고서와 실제 테스트 수를 확인하세요.**", ""] + [f"- {item}" for item in warnings] if warnings else ["✅ 같음"]

    if counts["실행 불가"]:
        log_lines = Path(args.log).read_text(errors="replace").splitlines() if Path(args.log).exists() else []
        errors = [line for line in log_lines if "error:" in line][:10] or log_lines[-15:]
        lines += ["", "### 실행 불가 원인 (xcodebuild 로그 발췌)", "", "```", *errors, "```"]

    lines += ["", "## 실패 유형별 요약", ""]
    if failure_groups:
        lines += ["| 유형 | 개수 | 케이스 |", "|---|---:|---|"]
        for kind, items in failure_groups.items():
            lines.append(f"| {cell(kind)} | {len(items)} | {cell(', '.join(items))} |")
    else:
        lines.append("실패 없음")

    for suite in per_suite:
        suite_rows = [row for row in rows if row[0] == suite]
        if not suite_rows:
            continue
        lines += ["", f"## {suite} 케이스", ""]
        if suite == "식사":
            lines += ["| 결과 | ID | 입력 | 기대값 | 실제 결과 | 질문 | 실패 사유 |", "|---|---|---|---|---|---:|---|"]
        else:
            lines += ["| 결과 | ID | 입력 | 기대값 | 실제 결과 | 실패 사유 |", "|---|---|---|---|---|---|"]
        for _, case, record, text in suite_rows:
            if record is None:
                values = ["⚪ 실행 불가", case["id"], text, "", "", ""]
                if suite == "식사":
                    values.insert(5, "")
            else:
                mark = "✅ 통과" if record["passed"] else "❌ 실패"
                values = [mark, case["id"], record["input"], record["expected"], record["actual"], "; ".join(record["reasons"])]
                if suite == "식사":
                    values.insert(5, record["questions"] if record["questions"] is not None else "")
            lines.append("| " + " | ".join(cell(v) for v in values) + " |")

    if unrecorded:
        lines += ["", f"## {UNRECORDED}", "", "`report()`를 쓰지 않아 기대값·실제 결과가 없고, xcresult의 결과만 적는다.", "",
                  "| 결과 | 묶음 | 테스트 | 인자 |", "|---|---|---|---|"]
        for _, info in unrecorded:
            for argument, status in info["runs"]:
                values = ["❌ 실패" if status == "실패" else "✅ 통과", info["suite"], info["name"], argument]
                lines.append("| " + " | ".join(cell(v) for v in values) + " |")

    # 통과해도 남기는 점검 상세(예: L03 대표 분량 음식 점검의 원인별 목록). details가 없는 기록은 표시하지 않는다.
    detailed = [(case, record) for _, case, record, _ in rows if record and record.get("details")]
    for case, record in detailed:
        details = record["details"]
        causes = [line for line in details[1:] if line.startswith("원인 ")]
        inputs = [line for line in details[1:] if line.startswith("입력 ")]
        lines += ["", f"## 점검 상세: {case['id']}", "", cell(details[0]), ""]
        if causes:
            lines += ["| 원인 | 건수 | 목록 |", "|---|---:|---|"]
            for line in causes:
                head, _, items = line[len("원인 "):].partition(": ")
                name, _, count = head.rpartition(" ")
                lines.append(f"| {cell(name)} | {cell(count.removesuffix('건'))} | {cell(items)} |")
        if inputs:
            lines += ["", "<details><summary>입력별 기록 자료</summary>", ""]
            lines += [f"- {cell(line[len('입력 '):])}" for line in inputs]
            lines += ["", "</details>"]

    asked = [(case, record) for suite, case, record, _ in rows if suite == "식사" and record and record["questionLog"]]
    if asked:
        lines += ["", "## 확인 질문 기록", "", "첫 번째 선택지를 고르는 것으로 진행했습니다.", ""]
        for case, record in asked:
            lines.append(f"- **{case['id']} {record['input']}**")
            lines += [f"  - {cell(entry)}" for entry in record["questionLog"]]

    Path(args.output).write_text("\n".join(lines) + "\n")
    print(f"테스트 {len(units)}개: 통과 {counts['통과']}, 실패 {counts['실패']}, 실행 불가 {counts['실행 불가']}")
    print("개수 확인: " + ("경고 " + " / ".join(warnings) if warnings else "xcodebuild와 같음"))


if __name__ == "__main__":
    main()
