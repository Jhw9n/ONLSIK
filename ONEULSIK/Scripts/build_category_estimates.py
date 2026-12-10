#!/usr/bin/env python3
"""식약처 음식 DB 대분류별 "종류 기준 추정" 값을 만든다(2026-12-10, #63 4b).

원본: 식품의약품안전처 식품영양성분 DB, 음식(xlsx). FoodCatalog.sqlite·DishServings.json을 만든 파일과 같은지 SHA-256으로 확인한다.
입력: 번들 DB(FoodCatalog.sqlite, 읽기 전용)의 '음식' 분류 브랜드 없는 자료, DishServings.json(1인분 중량)
출력: ONEULSIK/Resource/Data/CategoryEstimates.json

규칙(2026-12-10 2차, #63: g 자료만, 1인분 값은 1인분마다 계산한 값의 가운데 값)
- 분류 단위는 원본의 식품대분류명이다. 식품중분류명은 번들 음식 5,550건 중 4,029건이 "해당없음"이고,
  나머지도 주재료 이름(소고기·무 등)이라 한 분류에 자료 10건을 채우지 못한다.
- 기준 단위가 g인 자료만 쓴다. mL 자료(급식·외식 계산값)는 넣지 않는다.
- 한 분류에 g 자료가 10건 이상일 때만 쓴다(모자라면 제외 목록에 건수와 함께 남긴다).
- 100g당 열량·탄수화물·단백질·지방은 각각 가운데 값이다. 짝수 건이면 가운데 두 값의 평균(D5 규칙). 입력이 g일 때 쓴다.
- 1인분 값: DishServings.json에 1인분 무게(g, 1,000 미만)가 있는 같은 분류 g 자료마다 "100g당 값 × 1인분 무게 ÷ 100"을
  계산하고, 영양소마다 그 가운데 값을 쓴다. 계산에 쓴 1인분 무게의 가운데 값도 함께 넣는다. 5건 미만이면 비워 둔다(null).
- 식사 추정에 맞지 않는 분류(EXCLUDED)는 뺀다.
- 종류 분류 예시(examples, 2026-12-10 #65): 분류마다 그 분류 브랜드 없는 '음식' 자료(단위 무관)의 대표식품명을 건수가 많은 순으로
  EXAMPLE_COUNT개(같은 건수는 이름 순). 기기 안 모델의 종류 분류 목록 "[번호. 분류 이름: 예시들]"에 쓴다.
- 0(모름)을 골라야 하는 예(unknownExamples): 여러 음식이 섞인 한 끼를 뜻하는 말(UNKNOWN_EXAMPLES). Swift에는 쓰지 않는다.
- 분류 코드(code)는 원본 식품대분류코드다. 음식 식품코드의 3~4번째 글자(예: D405-… → 05)와 같다(원본 19,617행 모두 확인).
- 표시 이름(DISPLAY_NAMES)은 화면에 "{이름} 기준 추정"으로 나온다. Swift에는 분류 이름을 쓰지 않는다.

사용법(프로젝트 폴더 ONEULSIK에서, openpyxl 필요):
  python3 -B Scripts/build_category_estimates.py <식약처_음식_DB.xlsx> [--check]
"""
import argparse
import collections
import hashlib
import json
import sqlite3
import statistics
import sys
from pathlib import Path

import openpyxl

ROOT = Path(__file__).resolve().parents[1]
DATABASE = ROOT / "ONEULSIK/Resource/Data/FoodCatalog.sqlite"
SERVINGS = ROOT / "ONEULSIK/Resource/Data/DishServings.json"
OUTPUT = ROOT / "ONEULSIK/Resource/Data/CategoryEstimates.json"
EXPECTED_SHA256 = "1ef3551f9a1d0ee87891d6306fa22bbd6a7ffcc90f2c70a4a184dbfe3fce6ea6"
MINIMUM_ROWS = 10
MINIMUM_SERVINGS = 5
EXAMPLE_COUNT = 6
# 0(모름)을 골라야 하는 예: 여러 음식이 섞인 한 끼(분류 하나의 가운데 값으로 계산하면 크게 틀린다. 예: 한솥 새치도시락 → 김치류 27kcal)
UNKNOWN_EXAMPLES = ["도시락", "정식", "세트", "뷔페", "한상", "코스"]
SERVING_LIMIT = 1000

# 원본 대분류명 → 화면 표시 이름
DISPLAY_NAMES = {
    "밥류": "밥류",
    "죽 및 스프류": "죽·스프류",
    "면 및 만두류": "면·만두류",
    "국 및 탕류": "국·탕류",
    "찌개 및 전골류": "찌개·전골류",
    "찜류": "찜류",
    "구이류": "구이류",
    "전·적 및 부침류": "전·부침류",
    "볶음류": "볶음류",
    "조림류": "조림류",
    "튀김류": "튀김류",
    "나물·숙채류": "나물류",
    "생채·무침류": "무침류",
    "김치류": "김치류",
    "빵 및 과자류": "빵·과자류",
}

# 식사 추정에 맞지 않아 빼는 분류와 이유. 그 밖의 분류는 g 자료가 10건 미만이면 건수와 함께 제외 목록에 남는다.
EXCLUDED = {
    "음료 및 차류": "음료",
    "장류, 양념류": "장·양념",
    "젓갈류": "젓갈",
    "장아찌·절임류": "절임(짠 곁들임)",
}


def median(values):
    ordered = sorted(values)
    middle = len(ordered) // 2
    return ordered[middle] if len(ordered) % 2 else (ordered[middle - 1] + ordered[middle]) / 2


def rounded(value):
    value = round(value, 2)
    return int(value) if float(value).is_integer() else value


def build(source):
    with source.open("rb") as handle:
        digest = hashlib.file_digest(handle, "sha256").hexdigest()
    if digest != EXPECTED_SHA256:
        sys.exit(f"원본 SHA-256이 다릅니다: {digest} (기대: {EXPECTED_SHA256})")
    database = sqlite3.connect(f"file:{DATABASE}?mode=ro", uri=True)
    foods = {row[0]: row[1:] for row in database.execute(
        "select id, basis_unit, calories, carbohydrates, protein, fat from foods where category = '음식' and brand = ''")}
    database.close()
    servings = json.loads(SERVINGS.read_text(encoding="utf-8"))["servings"]

    groups = collections.defaultdict(list)
    serving_groups = collections.defaultdict(list)
    representatives = collections.defaultdict(collections.Counter)
    seen_categories = collections.Counter()
    codes = {}
    book = openpyxl.load_workbook(source, read_only=True, data_only=True)
    for sheet in book:
        rows = sheet.values
        headers = next(rows)
        for values in rows:
            row = dict(zip(headers, values))
            food_id = str(row.get("식품코드") or "").strip()
            if food_id not in foods:
                continue
            category = str(row.get("식품대분류명") or "").strip()
            code = str(row.get("식품대분류코드") or "").strip()
            if food_id[2:4] != code or codes.setdefault(category, code) != code:
                sys.exit(f"식품코드와 대분류코드가 맞지 않음: {food_id} {code} {category}")
            unit, *nutrients = foods[food_id]
            seen_categories[category] += 1
            representative = str(row.get("대표식품명") or "").strip()
            if representative:
                representatives[category][representative] += 1
            groups[(category, unit)].append(nutrients)
            serving = servings.get(food_id)
            if serving and serving[1] == unit and serving[0] < SERVING_LIMIT:
                serving_groups[(category, unit)].append((serving[0], nutrients))
    book.close()

    excluded = dict(EXCLUDED)
    for category in sorted(seen_categories):
        if category in EXCLUDED:
            continue
        count = len(groups.get((category, "g"), []))
        if count < MINIMUM_ROWS:
            excluded[category] = f"브랜드 없는 g 자료 {count}건(10건 미만)"
    unknown = sorted(set(seen_categories) - set(DISPLAY_NAMES) - set(excluded))
    if unknown:
        sys.exit(f"표시 이름도 제외 이유도 없는 분류: {unknown}")
    keys = ("calories", "carbohydrateGrams", "proteinGrams", "fatGrams")
    categories = []
    for category, name in DISPLAY_NAMES.items():
        if category in excluded:
            continue
        rows = groups.get((category, "g"), [])
        calories = [row[0] for row in rows]
        quartiles = statistics.quantiles(calories, n=4)
        servings_g = serving_groups.get((category, "g"), [])
        serving = None
        if len(servings_g) >= MINIMUM_SERVINGS:
            per_serving = [[value * weight / 100 for value in nutrients] for weight, nutrients in servings_g]
            serving_calories = [row[0] for row in per_serving]
            serving_quartiles = statistics.quantiles(serving_calories, n=4)
            serving = {
                "count": len(servings_g),
                "amount": rounded(median([weight for weight, _ in servings_g])),
                "nutrition": {key: rounded(median([row[index] for row in per_serving])) for index, key in enumerate(keys)},
                "caloriesQuartiles": [rounded(serving_quartiles[0]), rounded(serving_quartiles[2])],
            }
        categories.append({
            "id": len(categories) + 1, "code": codes[category], "sourceName": category, "name": name,
            "count": len(rows),
            "examples": [name for name, _ in sorted(representatives[category].items(), key=lambda item: (-item[1], item[0]))[:EXAMPLE_COUNT]],
            "per100g": {key: rounded(median([row[index] for row in rows])) for index, key in enumerate(keys)},
            "caloriesQuartiles": [rounded(quartiles[0]), rounded(quartiles[2])],
            "serving": serving,
        })
    return digest, categories, excluded


def render(digest, source_name, categories, excluded):
    document = {
        "source": {
            "title": "식품의약품안전처 식품영양성분 DB, 음식",
            "version": "2026-08-28",
            "file": source_name,
            "sha256": digest,
            "column": "식품대분류명",
        },
        "displayFormat": "{name} 기준 추정",
        "basisFormat": "{name} 자료 가운데 값 기준",
        "basisNote": "번들 DB '음식' 분류의 브랜드 없는 g 기준 자료를 식품대분류별로 모아 100g당 열량·탄단지 각각의 가운데 값을 쓴다"
                     "(짝수 건이면 가운데 두 값의 평균, 입력이 g일 때). 1인분 값은 DishServings.json에 1인분 무게(g, 1,000 미만)가 있는 자료마다 "
                     "100g당 값 × 1인분 무게 ÷ 100을 계산한 값의 가운데 값이고, 계산에 쓴 1인분 무게의 가운데 값을 함께 둔다(5건 미만이면 비운다). "
                     "g 자료가 10건 미만인 분류는 쓰지 않는다. mL 자료는 넣지 않는다(2026-12-10, #63). 생성: Scripts/build_category_estimates.py",
        "unknownExamples": {
            "description": "여러 음식이 섞인 한 끼(도시락·정식·세트 등)는 분류 하나로 계산하지 않고 0(모름)을 고른다",
            "words": UNKNOWN_EXAMPLES,
        },
        "excluded": excluded,
        "categories": categories,
    }
    return json.dumps(document, ensure_ascii=False, indent=2) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    digest, categories, excluded = build(args.source)
    text = render(digest, args.source.name, categories, excluded)
    for category in categories:
        low, high = category["caloriesQuartiles"]
        serving = category["serving"]
        line = (f'{category["id"]:>2} {category["name"]:<8} g {category["count"]:>4}건 100g당 {category["per100g"]["calories"]}kcal '
                f'(사분위 {low}~{high}) 예시 {", ".join(category["examples"])}')
        if serving:
            s_low, s_high = serving["caloriesQuartiles"]
            spread = (s_high - s_low) / serving["nutrition"]["calories"]
            line += (f' | 1인분 {serving["count"]}건 {serving["nutrition"]["calories"]}kcal (사분위 {s_low}~{s_high}, 범위/가운데 {spread:.2f}) '
                     f'무게 {serving["amount"]}g')
        else:
            line += " | 1인분 자료 5건 미만"
        print(line)
    for name, reason in excluded.items():
        print(f"제외: {name} ({reason})")
    if args.check:
        same = OUTPUT.exists() and OUTPUT.read_text(encoding="utf-8") == text
        print("기존 파일과 같음" if same else "기존 파일과 다름")
        sys.exit(0 if same else 1)
    OUTPUT.write_text(text, encoding="utf-8")
    print(f"{OUTPUT.relative_to(ROOT)}: {OUTPUT.stat().st_size} bytes, {len(categories)} categories")


if __name__ == "__main__":
    main()
