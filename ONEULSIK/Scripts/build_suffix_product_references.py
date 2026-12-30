#!/usr/bin/env python3
"""흔한 음식인데 '음식' 자료에 같은 이름이 없고 업체 제품만 있는 음식을 참고표(FoodReferences.json)로 바로 연결한다(2026-12-10, #65 4c).

대상(FOODS): 리조또·핫바·컵밥. 실기기 평가(PR #64 댓글)에서 종류 기준 추정이나 다른 음식 추천으로 내려가 틀린 음식이다.
부리또·포케(2026-12-24 사용자 결정, #95): 찾지 못해 직접 검색으로 끝나던 음식이다. 이름이 정확히 같은 제품은 없어 끝말 묶음을 쓰고,
끝말이 여러 개이며 여러 개 든 포장·대용량을 빼려고 한 끼 단품 무게만 모은다(PRODUCT_GROUPS).

가츠동·오코노미야키(2026-12-30 사용자 결정, #97): 같은 이름 제품이 한두 개뿐이라 값이 치우치던 음식이다. 부리또와 같은 방식.
제육도시락(2026-12-30 사용자 결정, #97): 한 끼 메뉴 끝말 묶음(MealSuffixEstimates.json, #71)의 제육도시락과 같은 묶음·값을 쓴다
(MEAL_SUFFIX_GROUPS, 값이 다르면 멈춘다).

순서
1. 식약처 「외식 영양성분 자료집」(2012~2017, SHA 확인한 PDF)에 같은 음식이 있으면 그 값을 우선한다(#45, guideSource).
   2026-12-10 확인: 여섯 권 모두 리조또·핫바·컵밥이 없다(2012·2013·2015·2017은 pdftotext, 2014·2016은 이미지라 OCR로 확인).
   그래서 GUIDE_VALUES는 비어 있고, 자료집에 생기면 여기에 값을 적는다(그때는 sameNameMedian.guideSource를 쓴다).
2. 자료집에 없으면 이름이 그 음식으로 끝나는 업체 제품만 모은다.
   - 업체 이름이 있고 기준 단위가 g이며 포장 무게(g)가 있는 자료. 이름 끝의 괄호 설명(예: "(냉동)")은 떼고 본다.
   - 정규화한 이름(validate_food_references.normalized, 앱과 같은 규칙)이 음식 이름으로 끝나야 한다.
     예: '땡초핫바'는 넣고 '핫바베큐소스'·'휴게소핫바김밥'은 뺀다(다른 음식).
   - 원료 제품 제외(ExcludedProductCategories.json, #57 D3)는 그대로 적용한다.
   - 묶음이 MINIMUM_PRODUCTS개 미만이면 만들지 않고 알린다.
3. 100g당 열량·탄수화물·단백질·지방은 열량으로 정렬한 가운데 제품(짝수면 가운데 두 제품의 평균, D5)이다.
   1개 분량은 포장 무게의 가운데 값(짝수면 가운데 두 값의 평균)이다. 단, 개당 무게 표(PieceWeights.json, #57)에 그 음식의
   1개 무게가 이미 있으면 그 값을 쓴다. 사용자가 정한 분량(PORTION_DECISIONS, 예: 리조또 400g = 식당 한 접시)은 둘보다 우선한다(예: 핫바 100g = 단품 포장 가운데 값. 이 묶음은 여러 개 든 봉지 포장이 섞여 포장 무게 가운데 값이 500g이다). 지정 자료(referenceID)는 가운데 제품(짝수면 둘 중 열량이 낮은 쪽).
4. 참고표 항목은 기존 필드로만 적는다: allowsBrandedProduct(업체 제품 자료를 가리킴), sameNameMedian(묶음 가운데 값, count = 제품 수),
   estimatedPortions(FOODS의 단위 = 1개 분량). 앱 카드는 "이름이 '{음식}'으로 끝나는 제품 N개 가운데 값 기준"을 보여 준다.
   생성 항목은 basisNote가 GENERATED_PREFIX로 시작한다(build_dish_order_aliases.py는 이 항목의 sameNameMedian을 다시 계산하지 않는다).

DB(FoodCatalog.sqlite)는 읽기 전용으로 연다.

사용법(프로젝트 폴더 ONEULSIK에서):
  python3 -B Scripts/build_suffix_product_references.py report   # 묶음·뺀 제품·값 출력
  python3 -B Scripts/build_suffix_product_references.py apply    # FoodReferences.json에 넣는다(이 스크립트가 넣은 항목은 바꿔 넣음)
  python3 -B Scripts/build_suffix_product_references.py check    # 지금 파일과 같은지(다르면 종료 코드 1)
"""
import json
import re
import sqlite3
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from validate_food_references import normalized  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "ONEULSIK/Resource/Data"
REFERENCES = DATA / "FoodReferences.json"
GENERATED_PREFIX = "제품 이름 끝말 가운데 값(#65)"
DISH_ALIAS_PREFIX = "어순 별칭(#51)"
# 음식 → 1개 분량을 적을 단위(estimatedPortions 키). 수량 없는 입력은 앱 규칙대로 "인분"이 있으면 1인분, 없으면 첫 단위다
# (AIMealEntryService.inputWithAssumedUnit, 참고표 규칙). 리조또는 한 접시 음식이라 1인분, 핫바·컵밥은 한 개씩 사 먹는 음식이라 1개.
FOODS = {"리조또": ["개", "인분"], "핫바": ["개"], "컵밥": ["개"], "부리또": ["개"], "포케": ["인분", "그릇"],
         "가츠동": ["인분", "그릇", "개"], "오코노미야키": ["개", "인분"], "제육도시락": ["개", "인분"]}
# 끝말이 여러 개이거나 단품 무게만 모으는 음식(#95): endings는 이름 끝말(하나라도 맞으면 넣음, 끝의 괄호 설명은 떼지 않음),
# weights는 포장 무게 범위(g, 양 끝 포함), aliases는 참고표 별칭. 끝말은 productNameEndings로 적어 앱 카드 문구에 그대로 보인다.
PRODUCT_GROUPS = {
    "부리또": {"endings": ["부리또", "브리또", "부리토"], "weights": (70, 350), "aliases": ["브리또", "부리토", "브리토"]},
    "포케": {"endings": ["포케", "포케샐러드", "포케볼"], "weights": (100, 500), "aliases": []},
    "가츠동": {"endings": ["가츠동", "가쓰동", "카츠동"], "weights": (200, 600), "aliases": ["가쓰동", "카츠동"]},
    "오코노미야키": {"endings": ["오코노미야키", "오코노미야끼"], "weights": (200, 400), "aliases": ["오코노미야끼"]},
}
# 1개 분량을 사용자가 정한 음식(포장 무게 가운데 값·개당 무게 표보다 우선): 음식 → (g, basisNote에 남길 근거)
PORTION_DECISIONS = {
    "리조또": (400, "1인분·1개 400g은 식당 한 접시 기준 내부 기준(사용자 결정, 2026-12-10; 식당 1접시 300~400g 내외, "
                   "식약처 리조또 밀키트 2건 1인분 약 405~444g). 편의점 제품 포장 무게 가운데 값 230g은 쓰지 않음"),
    "부리또": (125, "1개 125g은 이 묶음의 단품 포장 무게 가운데 값(사용자 결정 내부 기준(2026-12-24), #95)"),
    "가츠동": (500, "1인분·1그릇·1개 500g은 외식 영양성분 자료집 덮밥 대표 분량(제육덮밥·불고기덮밥 500g)을 빌린 값(사용자 결정 내부 기준(2026-12-30), #97)"),
    "오코노미야키": (310, "1인분·1개 310g은 이 묶음의 단품 포장 무게 가운데 값(사용자 결정 내부 기준(2026-12-30), #97)"),
    "제육도시락": (406.5, "1인분·1개 406.5g은 한 끼 메뉴 끝말 묶음(MealSuffixEstimates.json, #71)의 포장 무게 가운데 값(사용자 결정 내부 기준(2026-12-30), #97)"),
    "포케": (280, "1인분·1그릇 280g은 이 묶음의 단품 포장 무게 가운데 값(사용자 결정 내부 기준(2026-12-24), #95)"),
}
GUIDE_VALUES = {}
# 한 끼 메뉴 끝말 묶음(MealSuffixEstimates.json, #71)과 같은 묶음을 쓰는 음식 → 그 묶음의 대상 끝말(DB에서 찾을 말). 값이 다르면 멈춘다.
MEAL_SUFFIX_GROUPS = {"제육도시락": "도시락"}
MINIMUM_PRODUCTS = 5
TRAILING_NOTE = re.compile(r"\s*[(\[][^()\[\]]*[)\]]\s*$")


def base_name(name):
    """이름 끝의 괄호 설명을 뗀 이름(여러 개면 모두)"""
    while TRAILING_NOTE.search(name):
        name = TRAILING_NOTE.sub("", name)
    return name


def direction(word):
    """'으로'/'로': 받침이 없거나 ㄹ 받침이면 '로'"""
    code = ord(word[-1]) - 0xAC00
    final = code % 28 if 0 <= code < 11172 else 0
    return "로" if final in (0, 8) else "으로"


def middle(values):
    ordered = sorted(values)
    half = len(ordered) // 2
    return ordered[half] if len(ordered) % 2 else (ordered[half - 1] + ordered[half]) / 2


def rounded(value):
    value = round(value, 4)
    return int(value) if float(value).is_integer() else value


def groups():
    database = sqlite3.connect(f"file:{DATA / 'FoodCatalog.sqlite'}?mode=ro", uri=True)
    database.row_factory = sqlite3.Row
    excluded_codes = {entry["code"] for entry in json.loads((DATA / "ExcludedProductCategories.json").read_text())["categories"]}
    result = {}
    for food in FOODS:
        group = PRODUCT_GROUPS.get(food)
        keys = tuple(normalized(ending) for ending in (group["endings"] if group else [food]))
        words = group["endings"] if group else [MEAL_SUFFIX_GROUPS.get(food, food)]
        rows = database.execute(f"SELECT * FROM foods WHERE {' OR '.join(['name LIKE ?'] * len(words))} ORDER BY id",
                                [f"%{word}%" for word in words]).fetchall()
        kept, dropped = [], []
        for row in rows:
            name = normalized(row["name"] if group else base_name(row["name"]))
            if not row["brand"]:
                dropped.append((row["name"], "업체 없음"))
            elif not name.endswith(keys):
                dropped.append((row["name"], "이름이 음식으로 끝나지 않음"))
            elif row["category_code"] in excluded_codes:
                dropped.append((row["name"], "원료 제품 제외"))
            elif row["basis_unit"] != "g" or not row["package_amount"] or row["package_unit"] != "g":
                dropped.append((row["name"], "g 포장 무게 없음"))
            elif group and not group["weights"][0] <= row["package_amount"] <= group["weights"][1]:
                dropped.append((row["name"], "단품 무게 아님"))
            else:
                kept.append(row)
        result[food] = (kept, dropped, len(rows))
    database.close()
    return result


def check_meal_suffix(food, median, weight):
    """한 끼 메뉴 끝말 묶음(#71)과 같은 묶음을 쓰는 음식은 그 표의 값과 같아야 한다."""
    if food not in MEAL_SUFFIX_GROUPS:
        return
    group = next((item for item in json.loads((DATA / "MealSuffixEstimates.json").read_text())["groups"]
                  if item["suffix"] == normalized(food)), None)
    expected = group and (group["count"], group["pieceAmount"], *group["per100g"].values())
    actual = (median["count"], weight, median["calories"], median["carbohydrates"], median["protein"], median["fat"])
    if expected != actual:
        sys.exit(f"{food}: MealSuffixEstimates.json 묶음과 값이 다릅니다: {expected} / {actual}")


def entry(food, rows):
    ordered = sorted(rows, key=lambda row: (row["calories"], row["id"]))
    half = len(ordered) // 2
    picked = ordered[half:half + 1] if len(ordered) % 2 else ordered[half - 1:half + 1]
    chosen = picked[0]
    median = {
        "count": len(rows),
        "unit": "g",
        "calories": rounded(sum(row["calories"] for row in picked) / len(picked)),
        "carbohydrates": rounded(sum(row["carbohydrates"] for row in picked) / len(picked)),
        "protein": rounded(sum(row["protein"] for row in picked) / len(picked)),
        "fat": rounded(sum(row["fat"] for row in picked) / len(picked)),
    }
    package_weight = rounded(middle([row["package_amount"] for row in rows]))
    piece = next((entry for entry in json.loads((DATA / "PieceWeights.json").read_text())["entries"]
                  if entry["unit"] == "개" and normalized(food) in map(normalized, entry["names"])), None)
    decision = PORTION_DECISIONS.get(food)
    weight = decision[0] if decision else piece["grams"] if piece else package_weight
    check_meal_suffix(food, median, weight)
    quartiles = statistics.quantiles([row["calories"] for row in rows], n=4)
    group = PRODUCT_GROUPS.get(food)
    endings = group["endings"] if group else [food]
    ending_text = "·".join(f"'{ending}'" for ending in endings) + direction(endings[-1])
    weights = f", 단품 {group['weights'][0]}~{group['weights'][1]}g" if group else ""
    note = (f"{GENERATED_PREFIX}: '음식' 자료에 '{food}'가 없고 외식 영양성분 자료집(2012~2017)에도 없어, 이름이 {ending_text} 끝나는 "
            f"업체 제품(g, 포장 무게 있음, 원료 제품 제외{weights}) {len(rows)}개의 100g당 가운데 값"
            f"({'가운데 두 제품 평균' if len(picked) == 2 else '가운데 제품'}, 100g당 {median['calories']}kcal, "
            f"사분위 {rounded(quartiles[0])}~{rounded(quartiles[2])})을 쓴다. "
            + (f"{decision[1]}. " if decision
               else f"1개·1인분은 개당 무게 표(PieceWeights.json, #57)의 {weight}g(이 묶음의 포장 무게 가운데 값 {package_weight}g은 여러 개 든 포장이 섞인 값이라 쓰지 않음). "
               if piece else f"1개·1인분은 포장 무게 가운데 값 {weight}g. ")
            + "생성: Scripts/build_suffix_product_references.py")
    return {
        "name": food,
        "aliases": group["aliases"] if group else [],
        "referenceID": chosen["id"],
        "referenceName": chosen["name"],
        "amountUnit": "g",
        "source": chosen["source"],
        "sourceDate": chosen["source_date"],
        "category": chosen["category"],
        "allowsBrandedProduct": True,
        "estimatedPortions": {unit: weight for unit in FOODS[food]},
        **({"productNameEndings": endings} if group else {}),
        "basisNote": note,
        "sameNameMedian": median,
    }, quartiles, weight, package_weight


def build():
    entries, report = [], []
    for food, (rows, dropped, total) in groups().items():
        if food in GUIDE_VALUES:
            sys.exit(f"{food}: 자료집 값이 있는 음식은 아직 처리하지 않는다(GUIDE_VALUES 형식 정하기)")
        if len(rows) < MINIMUM_PRODUCTS:
            report.append((food, total, rows, dropped, None, None, None))
            continue
        item, quartiles, weight, package_weight = entry(food, rows)
        entries.append(item)
        report.append((food, total, rows, dropped, item, quartiles, (weight, package_weight)))
    return entries, report


def blocks(lines):
    """참고표 원문에서 항목 하나의 줄 범위(시작 "  {", 끝 "  }" 또는 "  },")"""
    result, start = [], None
    for index, line in enumerate(lines):
        if line == "  {":
            start = index
        elif line in ("  }", "  },") and start is not None:
            result.append((start, index))
            start = None
    return result


def rendered(entry):
    return ["  " + line for line in json.dumps(entry, ensure_ascii=False, indent=2).split("\n")]


def applied_text(entries):
    """이 스크립트가 넣은 항목을 빼고, 어순 별칭(build_dish_order_aliases.py가 끝에 넣는 항목) 앞에 새 항목을 넣은 원문.
    손으로 넣은 항목과 어순 별칭 항목의 줄은 그대로 둔다."""
    lines = REFERENCES.read_text().split("\n")
    found = blocks(lines)
    items = []
    for start, end in found:
        item = json.loads("\n".join(lines[start:end]) + "\n  }")
        items.append((item, lines[start:end] + ["  }"]))
    note = lambda item: item.get("basisNote", "")
    # 파일 순서는 그대로 두고, 이 스크립트 항목만 빼서 첫 어순 별칭 항목 앞(없으면 끝)에 넣는다.
    others = [(item, text) for item, text in items if not note(item).startswith(GENERATED_PREFIX)]
    position = next((index for index, (item, _) in enumerate(others) if note(item).startswith(DISH_ALIAS_PREFIX)), len(others))
    texts = [text for _, text in others]
    ordered = texts[:position] + [rendered(item) for item in entries] + texts[position:]
    body = []
    for index, text in enumerate(ordered):
        body += text[:-1] + [text[-1] + ("," if index < len(ordered) - 1 else "")]
    return "\n".join(lines[:found[0][0]] + body + lines[found[-1][1] + 1:])


def main(argv):
    command = argv[1] if len(argv) > 1 else "report"
    entries, report = build()
    if command == "report":
        for food, total, rows, dropped, item, quartiles, weight in report:
            print(f"== {food}: 이름에 포함 {total}개, 묶음 {len(rows)}개")
            reasons = {}
            for name, reason in dropped:
                reasons.setdefault(reason, []).append(name)
            for reason, names in reasons.items():
                print(f"   뺌({reason}) {len(names)}개: {', '.join(names[:12])}")
            if item is None:
                print(f"   묶음이 {MINIMUM_PRODUCTS}개 미만이라 만들지 않음")
                continue
            median = item["sameNameMedian"]
            print(f"   100g당 {median['calories']}kcal (사분위 {rounded(quartiles[0])}~{rounded(quartiles[2])}), 탄 {median['carbohydrates']} 단 {median['protein']} 지 {median['fat']}")
            print(f"   1개 {weight[0]}g(포장 무게 가운데 값 {weight[1]}g) → {rounded(median['calories'] * weight[0] / 100)}kcal, 지정 자료 {item['referenceID']} {item['referenceName']}")
        return 0
    text = applied_text(entries)
    json.loads(text)
    if command == "check":
        same = REFERENCES.read_text() == text
        print("같음" if same else "다름: apply로 다시 만드세요")
        return 0 if same else 1
    if command == "apply":
        REFERENCES.write_text(text)
        print(f"{REFERENCES.relative_to(ROOT)}: 생성 항목 {len(entries)}개({', '.join(item['name'] for item in entries)})")
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
