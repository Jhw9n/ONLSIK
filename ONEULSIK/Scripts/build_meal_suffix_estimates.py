#!/usr/bin/env python3
"""한 끼 메뉴 끝말 묶음 추정값(MealSuffixEstimates.json)을 만든다(2026-12-11, #71 4d).

DB에서 찾을 수 없는 도시락 입력(예: '새치 고기고기 도시락')에 "비슷한 도시락 제품 가운데 값으로 추정" 칸을 보여 주려고,
이름이 대상 끝말(한 끼 메뉴 단어, 지금은 '도시락')로 끝나는 업체 제품을 끝부분(예: '고기도시락', '치킨도시락')별로 묶는다.

설정(settings): 출력 JSON의 settings를 읽는다(파일이 없으면 DEFAULT_SETTINGS).
- targets: 대상 끝말 목록. 이번에는 ["도시락"]만.
- minimumProducts: 묶음 최소 제품 수(30).
- minimumPrefixLength: 대상 끝말 앞에 붙는 말의 최소 글자 수(2). '기도시락'·'스도시락'처럼 낱말이 아닌 한 글자 끝부분을 뺀다.
  대상 끝말 자체(예: '도시락' 전체 묶음)는 늘 남긴다.

묶음 규칙(4c 이름 끝말 규칙, Scripts/build_suffix_product_references.py와 같음)
- 업체 이름이 있고 기준 단위가 g이며 포장 무게(g)가 있는 자료. 원료 제품 제외(ExcludedProductCategories.json).
- 이름 끝의 괄호 설명을 떼고 정규화(validate_food_references.normalized, 앱 FoodReferenceCatalog.normalized와 같은 규칙: 공백·기호 제거,
  표기 변형 통일)한 이름이 대상 끝말로 끝나는 제품만.
- 묶음 후보: 그 제품 이름들의 끝부분(대상 끝말을 포함한 길이 이상) 가운데 제품이 minimumProducts개 이상인 것.
  1) 같은 제품 묶음을 가진 짧은 끝말과 긴 끝말이 함께 남으면 긴 쪽만 남긴다(예: '킨도시락'·'치킨도시락' → '치킨도시락').
  2) 대상 끝말 앞의 말이 minimumPrefixLength글자 미만이면 뺀다(예: '기도시락', '밥도시락').
- 값: 100g당 열량·탄단지는 열량으로 정렬한 가운데 제품(짝수면 가운데 두 제품의 평균, D5). 1개 분량은 포장 무게의 가운데 값
  (짝수면 가운데 두 값의 평균), 1개 열량 = 100g당 열량 × 1개 분량 ÷ 100. 한 팩 열량 사분위는 제품마다 100g당 열량 × 포장 무게 ÷ 100의
  사분위(statistics.quantiles, n=4)와 가운데 값.

앱(Swift)은 끝말·표시 문구를 이 JSON에서만 읽는다. DB(FoodCatalog.sqlite)는 읽기 전용으로 연다.

사용법(프로젝트 폴더 ONEULSIK에서):
  python3 -B Scripts/build_meal_suffix_estimates.py report   # 후보·남긴 묶음·값 출력
  python3 -B Scripts/build_meal_suffix_estimates.py apply    # JSON 쓰기
  python3 -B Scripts/build_meal_suffix_estimates.py check    # 지금 파일과 같은지(다르면 종료 코드 1)
"""
import json
import sqlite3
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from validate_food_references import normalized  # noqa: E402
from build_suffix_product_references import base_name, middle, rounded  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "ONEULSIK/Resource/Data"
OUTPUT = DATA / "MealSuffixEstimates.json"
DEFAULT_SETTINGS = {"targets": ["도시락"], "minimumProducts": 30, "minimumPrefixLength": 2}


def settings():
    if OUTPUT.exists():
        return json.loads(OUTPUT.read_text())["settings"]
    return DEFAULT_SETTINGS


def products(target):
    database = sqlite3.connect(f"file:{DATA / 'FoodCatalog.sqlite'}?mode=ro", uri=True)
    database.row_factory = sqlite3.Row
    excluded_codes = {entry["code"] for entry in json.loads((DATA / "ExcludedProductCategories.json").read_text())["categories"]}
    key = normalized(target)
    rows = []
    for row in database.execute("SELECT * FROM foods WHERE name LIKE ? ORDER BY id", (f"%{target}%",)):
        name = normalized(base_name(row["name"]))
        if (row["brand"] and name.endswith(key) and row["category_code"] not in excluded_codes
                and row["basis_unit"] == "g" and row["package_amount"] and row["package_unit"] == "g"):
            rows.append((name, row))
    database.close()
    return rows


def candidates(target, rows, config):
    """끝말 → 제품 묶음. 반환: (남긴 끝말 목록, 뺀 끝말과 이유)"""
    key = normalized(target)
    members = {}
    for name, row in rows:
        for length in range(len(key), len(name) + 1):
            members.setdefault(name[-length:], set()).add(row["id"])
    big = {suffix: ids for suffix, ids in members.items() if len(ids) >= config["minimumProducts"]}
    dropped = []
    kept = []
    for suffix, ids in big.items():
        longer = [other for other, other_ids in big.items() if other != suffix and other.endswith(suffix) and other_ids == ids]
        if longer:
            dropped.append((suffix, len(ids), f"같은 제품 묶음의 긴 끝말 '{max(longer, key=len)}'을 남김"))
        elif suffix != key and len(suffix) - len(key) < config["minimumPrefixLength"]:
            dropped.append((suffix, len(ids), f"'{key}' 앞의 말이 {config['minimumPrefixLength']}글자 미만"))
        else:
            kept.append(suffix)
    kept.sort(key=lambda suffix: (-len(big[suffix]), suffix))
    dropped.sort(key=lambda item: (-item[1], item[0]))
    return kept, dropped


def group(target, suffix, rows):
    picked_rows = [row for name, row in rows if name.endswith(suffix)]
    ordered = sorted(picked_rows, key=lambda row: (row["calories"], row["id"]))
    half = len(ordered) // 2
    picked = ordered[half:half + 1] if len(ordered) % 2 else ordered[half - 1:half + 1]
    per100g = {
        "calories": rounded(sum(row["calories"] for row in picked) / len(picked)),
        "carbohydrateGrams": rounded(sum(row["carbohydrates"] for row in picked) / len(picked)),
        "proteinGrams": rounded(sum(row["protein"] for row in picked) / len(picked)),
        "fatGrams": rounded(sum(row["fat"] for row in picked) / len(picked)),
    }
    amount = rounded(middle([row["package_amount"] for row in picked_rows]))
    packs = [row["calories"] * row["package_amount"] / 100 for row in picked_rows]
    quartiles = statistics.quantiles(packs, n=4)
    return {
        "suffix": suffix,
        "target": normalized(target),
        "count": len(picked_rows),
        "per100g": per100g,
        "pieceAmount": amount,
        "pieceCalories": rounded(round(per100g["calories"] * amount / 100, 1)),
        "packCalories": {"q1": rounded(round(quartiles[0], 1)), "median": rounded(round(middle(packs), 1)),
                         "q3": rounded(round(quartiles[2], 1))},
    }


def build():
    config = settings()
    groups, notes = [], []
    for target in config["targets"]:
        rows = products(target)
        kept, dropped = candidates(target, rows, config)
        groups += [group(target, suffix, rows) for suffix in kept]
        notes.append((target, len(rows), kept, dropped))
    return {
        "source": {"title": "식품의약품안전처 식품영양성분 DB, 가공식품", "version": "2026-08-28"},
        "settings": config,
        "displayFormat": "{suffix} 기준 추정",
        "basisFormat": "이름이 '{suffix}'{particle} 끝나는 제품 {count}개 가운데 값으로 추정",
        "basisNote": ("한 끼 메뉴 끝말(settings.targets)로 이름이 끝나는 업체 제품(g, 포장 무게 있음, 원료 제품 제외)을 끝부분별로 묶은 "
                      "100g당 가운데 값(열량 순 가운데 제품, 짝수면 가운데 두 제품 평균)과 포장 무게 가운데 값(1개). "
                      "DB 후보가 없는 입력(경로 d)이 끝말로 끝나면 가장 길게 맞는 묶음을 칸으로 보여 주고, 고를 때만 기록한다(2026-12-11, #71). "
                      "생성: Scripts/build_meal_suffix_estimates.py"),
        "groups": groups,
    }, notes


def text(data):
    return json.dumps(data, ensure_ascii=False, indent=2) + "\n"


def main():
    command = sys.argv[1] if len(sys.argv) > 1 else "report"
    data, notes = build()
    if command == "apply":
        OUTPUT.write_text(text(data))
        print(f"{OUTPUT.relative_to(ROOT)}: 묶음 {len(data['groups'])}개")
    elif command == "check":
        same = OUTPUT.exists() and OUTPUT.read_text() == text(data)
        print("같음" if same else "다름")
        sys.exit(0 if same else 1)
    else:
        for target, total, kept, dropped in notes:
            print(f"대상 끝말 '{target}': 제품 {total}개, 남긴 묶음 {len(kept)}개")
            for suffix, count, reason in dropped:
                print(f"   뺌 {suffix} {count}개: {reason}")
        for item in data["groups"]:
            pack = item["packCalories"]
            print(f"{item['suffix']}\t{item['count']}개\t100g당 {item['per100g']['calories']}kcal\t1개 {item['pieceAmount']}g\t"
                  f"{item['pieceCalories']}kcal\t한 팩 {pack['q1']}~{pack['median']}~{pack['q3']}")


if __name__ == "__main__":
    main()
