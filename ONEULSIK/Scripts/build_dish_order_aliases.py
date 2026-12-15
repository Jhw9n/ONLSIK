#!/usr/bin/env python3
"""식약처 '음식' 자료의 "분류 세부" 이름에서 사용자가 쓰는 "세부분류" 별칭 후보를 만든다(#51).

식약처 음식 DB는 "해장국 선지"처럼 "분류 세부" 순서로 이름을 붙여, 사용자가 쓰는 "선지해장국"(세부+분류)과
글자가 맞지 않는다. 이 스크립트는 띄어쓰기가 하나인 이름에서 "세부분류" 별칭을 만들고 걸러 낸 뒤 결과를 출력한다.
음식 DB(FoodCatalog.sqlite)는 읽기만 한다.

걸러 내는 규칙(뺀 이유를 함께 남긴다)
1. 업체 이름이 있는 자료, 가공식품·원재료는 대상이 아니다(브랜드 없는 '음식' 분류만).
2. 괄호·쉼표·슬래시·가운뎃점·숫자·영문이 있는 이름(상품명·설명이 붙은 이름)
3. 세부가 분류 이름 안에 이미 있거나, 분류가 세부 안에 있거나, 둘이 두 글자 이상 겹침(예: 호박볶음 호박, 홍합탕 홍합만)
4. 세부가 재료 비율·조리 상태 같은 수식어(예: 쌀, 홍합만, 채소만, 국물, 건더기, 생것, 소금제외), 조리에 쓴 양념·기름(기름·고춧가루·소금 등)
4-2. 세부가 요리 이름이면 이미 "재료 요리" 순서라 뺀다(예: 감자 소고기찌개, 가자미 매운탕, 개고기 수육)
5. 별칭이 길다(공백 없이 9글자 넘음)
6. 만든 별칭이 이미 다른 이름이다: 음식 DB의 다른 일반 음식·원재료 이름(브랜드 없음), 참고표(FoodReferences.json) 이름·별칭,
   술 표(DrinkReferences.json) 이름·별칭, 포장제품 표 이름·별칭, 대표 분량표(FoodPortion.swift) 이름
7. 서로 다른 두 이름에서 같은 별칭이 나옴
남은 별칭은 같은 이름의 자료 중 앱 검색이 남기는 하나(대표 자료 지정 표 > priority > 최신 기준일 > 식품코드,
g 자료 우선)를 가리킨다. 지정 자료와 이름·기준 단위(g·mL)가 같은 '음식' 자료(브랜드 없음)가 2건 이상이면
sameNameMedian에 가운데 값(100g·100mL당 열량·탄수화물·단백질·지방)을 적는다(2026-11-27 사용자 결정 #51, 2026-12-07 D5):
100당 열량으로 정렬해 홀수면 가운데 자료, 짝수면 가운데 두 자료의 평균(영양소도 같은 자료로). 앱은 지정 자료의 영양값을
이 값으로 바꿔 쓴다. g 자료와 mL 자료는 합치지 않고 지정 자료와 같은 단위 자료만 센다. 단위가 섞인 이름은 `mixed`로 목록을 낸다.
손으로 넣은 참고표 항목도 지정 자료가 브랜드 없는 '음식'이면 같은 규칙으로 sameNameMedian을 넣는다(apply, D5).
단, 외부 근거(외식 영양성분 자료집 등)에 맞춰 특정 자료를 지정한 항목은 "pinnedReference": true(지정 자료 고정)로 두고
sameNameMedian을 넣지 않는다(있으면 뺀다, 2026-12-07 사용자 결정). 대표 자료 지정 표(GuideRepresentatives.json)가 지정한 자료를
가리키는 항목도 같은 이유로 넣지 않는다. 앱 검색 경로도 이 자료들에는 가운데 값을 쓰지 않는다(근거를 남겨 지정한 자료가 우선).

사용법:
  python3 -B Scripts/build_dish_order_aliases.py report          # 개수·예시 출력
  python3 -B Scripts/build_dish_order_aliases.py excluded        # 뺀 이름 전체와 이유
  python3 -B Scripts/build_dish_order_aliases.py json            # 참고표 항목 형식(JSON)으로 출력
  python3 -B Scripts/build_dish_order_aliases.py apply           # FoodReferences.json의 생성 항목 묶음을 다시 만든다(처음이면 손으로 넣은 항목 뒤에 넣음).
                                                                  # 손으로 넣은 항목(묶음 앞뒤)은 줄을 그대로 두고, 사람이 정한 값(FoodReferenceOverrides.json)을 합친다(#81)
  python3 -B Scripts/build_dish_order_aliases.py check           # FoodReferences.json의 생성 항목이 지금 결과와 같은지(다르면 종료 코드 1)
  python3 -B Scripts/build_dish_order_aliases.py mixed           # 같은 이름 자료가 g·mL로 섞인 별칭(가운데 값은 지정 자료 단위 안에서만)
  python3 -B Scripts/build_dish_order_aliases.py split           # 같은 이름 '음식' 자료가 g·mL로 나뉜 이름 전체와 단위별 가운데 값
  python3 -B Scripts/build_dish_order_aliases.py median <이름> [g|mL]  # DB 이름 하나의 가운데 값

생성 항목은 basisNote가 GENERATED_PREFIX로 시작한다. 앱은 다른 참고표 항목과 똑같이 쓰고, 테스트 L02(참고표 대표 분량 연결)는
이 항목을 빼고 손으로 넣은 항목만 검사한다(항목이 많아 전체 분석 시간이 크게 늘어서, 2026-11-27 사용자 결정, #51).
"""
import json
import re
import sqlite3
import sys
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "ONEULSIK/Resource/Data"
SPELLING = json.loads((DATA / "SpellingVariants.json").read_text())["entries"]

# 4번 규칙: 재료 비율·조리 상태 같은 수식어(세부 자리에 오면 "세부분류"가 음식 이름이 되지 않음)
MODIFIER_WORDS = {"쌀", "국물", "건더기", "생것", "익힌것", "삶은것", "데친것", "찐것", "구운것", "마른것", "말린것", "냉동",
                  "혼합", "일반", "기타", "보통", "소", "중", "대", "작은것", "큰것", "반", "전체", "부위",
                  # 조리에 쓴 양념·기름(맛 이름이 아님. 간장·고추장·된장·양념은 '간장게장'처럼 이름이 되므로 남긴다)
                  "기름", "식용유", "참기름", "들기름", "고춧가루", "소금", "설탕", "식초", "깨", "참깨", "후추", "물엿",
                  # 부위(세부가 부위면 "부위+요리"가 다른 요리 이름처럼 읽힘: 간돼지고기, 목닭튀김)
                  "간", "허파", "목", "머리", "날개", "다리", "껍질"}
MODIFIER_SUFFIXES = ("만", "것", "류", "용", "제외", "첨가", "재배")
# 3-2번 규칙: 세부가 요리 이름이면 이미 "재료 요리" 순서다(예: 감자 소고기찌개, 가자미 매운탕, 개고기 수육)
DISH_ENDINGS = ("국", "탕", "찌개", "전골", "밥", "죽", "볶음", "조림", "구이", "찜", "전", "나물", "무침", "샐러드", "수육",
                "국수", "면", "튀김", "김밥", "말이", "쌈", "샌드위치", "버거", "피자", "떡", "빵", "덮밥", "스파게티", "냉채", "회", "젓",
                "만두", "스무디", "주스", "라떼", "모카", "커피", "탕수", "스테이크", "잡채", "겉절이", "김치", "우동", "불고기", "찜닭")
MAX_ALIAS_LENGTH = 9


GENERATED_PREFIX = "어순 별칭(#51)"
REFERENCES = DATA / "FoodReferences.json"


def normalized(value):
    """앱의 FoodReferenceCatalog.normalized와 같은 규칙(표기 변형은 SpellingVariants.json)."""
    value = unicodedata.normalize("NFKC", value).lower()
    for entry in SPELLING:
        for variant in entry["variants"]:
            value = re.sub(r"\s*".join(map(re.escape, variant.replace(" ", ""))), entry["standard"], value)
    return "".join(character for character in value if character.isalnum())


def same_name_median(rows, unit=None):
    """같은 이름 자료 묶음의 가운데 값. unit을 주면 그 기준 단위 자료만 센다(D5). 2건 미만이면 None,
    unit 없이 단위가 섞이면 "mixed"."""
    if unit is not None:
        rows = [row for row in rows if row["basis_unit"] == unit]
    if len(rows) < 2:
        return None
    units = {row["basis_unit"] for row in rows}
    if len(units) > 1:
        return "mixed"
    ordered = sorted(rows, key=lambda row: (row["calories"], row["id"]))
    middle = len(ordered) // 2
    picked = ordered[middle:middle + 1] if len(ordered) % 2 else ordered[middle - 1:middle + 1]

    def value(column):
        return round(sum(row[column] for row in picked) / len(picked), 4)

    return {
        "count": len(rows),
        "unit": next(iter(units)),
        "calories": value("calories"),
        "carbohydrates": value("carbohydrates"),
        "protein": value("protein"),
        "fat": value("fat"),
        "ids": sorted(row["id"] for row in rows),
    }


def overlaps(left, right):
    if left in right or right in left:
        return True
    return any(left[index:index + 2] in right for index in range(len(left) - 1))


def known_names():
    """이미 앱이 아는 이름(정규화 키 → 어디의 이름인지)"""
    names = {}

    def add(name, origin):
        names.setdefault(normalized(name), origin)

    for entry in json.loads(REFERENCES.read_text()):
        if entry.get("basisNote", "").startswith(GENERATED_PREFIX):
            continue
        for name in [entry["name"], *entry.get("aliases", [])]:
            add(name, "참고표")
    drinks = json.loads((DATA / "DrinkReferences.json").read_text())
    for entry in drinks["drinks"]:
        for name in [entry["name"], *entry.get("aliases", []), *entry.get("productNames", [])]:
            add(name, "술 표")
    for entry in json.loads((DATA / "PackagedFoodReferences.json").read_text()):
        for name in [entry["name"], *entry.get("aliases", [])]:
            add(name, "포장제품 표")
    source = (ROOT / "ONEULSIK/Models/FoodPortion.swift").read_text(encoding="utf-8")
    for match in re.finditer(r"Row\(names: \[([^\]]*)\]", source):
        for name in re.findall(r'"([^"]+)"', match.group(1)):
            add(name, "대표 분량표")
    return names


def guide_ids():
    data = json.loads((DATA / "GuideRepresentatives.json").read_text())
    entries = data["entries"] if isinstance(data, dict) else data
    return {entry["foodID"] for entry in entries if "foodID" in entry}


def build():
    database = sqlite3.connect(f"file:{DATA / 'FoodCatalog.sqlite'}?mode=ro", uri=True)
    database.row_factory = sqlite3.Row
    rows = database.execute(
        "SELECT * FROM foods WHERE category = '음식' AND brand = ''"
    ).fetchall()
    # 겹침 검사는 앱이 일반 음식으로 고를 수 있는 이름(브랜드 없는 음식·원재료)과 한다. 같은 이름의 업체 제품·가공식품은
    # 일반 음식 후보에서 빠지므로(제품을 원하는 입력이 아니면) 겹침으로 보지 않는다.
    all_keys = {normalized(row["name"]) for row in database.execute(
        "SELECT name FROM foods WHERE brand = '' AND category IN ('음식', '원재료성 식품')")}
    known = known_names()
    guides = guide_ids()

    by_name = {}
    for row in rows:
        by_name.setdefault(row["name"], []).append(row)

    accepted, excluded, mixed = [], [], []
    alias_sources = {}
    for name in sorted(by_name):
        parts = name.split(" ")
        if len(parts) != 2:
            continue
        category, detail = parts
        alias = detail + category
        key = normalized(alias)
        reason = None
        if re.search(r"[(),/ㆍ·\d A-Za-z]", category + detail):
            reason = "괄호·쉼표·숫자·영문"
        elif overlaps(detail, category):
            reason = "세부가 분류와 겹침"
        elif detail in MODIFIER_WORDS or detail.endswith(MODIFIER_SUFFIXES):
            reason = "세부가 수식어"
        elif detail.endswith(DISH_ENDINGS):
            reason = "세부가 요리 이름(이미 재료+요리 순서)"
        elif len(key) > MAX_ALIAS_LENGTH:
            reason = "긴 이름"
        elif key in all_keys:
            reason = "음식 DB에 이미 있는 이름"
        elif key in known:
            reason = f"{known[key]}에 이미 있는 이름"
        if reason:
            excluded.append((name, alias, reason))
            continue
        alias_sources.setdefault(key, []).append((name, alias))

    for key, sources in alias_sources.items():
        if len(sources) > 1:
            for name, alias in sources:
                excluded.append((name, alias, "다른 이름과 같은 별칭"))
            continue
        name, alias = sources[0]
        candidates = by_name[name]
        # 앱 검색이 같은 이름 자료 중 남기는 하나: 대표 자료 지정 > priority > 최신 기준일 > 식품코드. g 자료 먼저.
        candidates = sorted(candidates, key=lambda row: (
            row["basis_unit"] != "g", row["id"] not in guides, row["priority"], "".join(chr(0x10FFFF - ord(c)) for c in row["source_date"]), row["id"]))
        chosen = candidates[0]
        # 대표 자료 지정 표(GuideRepresentatives.json) 자료는 자료집 값에 맞춘 지정 자료라 가운데 값을 넣지 않는다(2026-12-07).
        median = None if chosen["id"] in guides else same_name_median(by_name[name], chosen["basis_unit"])
        units = sorted({row["basis_unit"] for row in by_name[name]})
        if len(units) > 1:
            mixed.append((alias, name, units))
        same_unit = sum(row["basis_unit"] == chosen["basis_unit"] for row in by_name[name])
        entry = {
            "name": alias,
            "aliases": [],
            "referenceID": chosen["id"],
            "referenceName": chosen["name"],
            "amountUnit": chosen["basis_unit"],
            "source": chosen["source"],
            "sourceDate": chosen["source_date"],
            "basisNote": f"{GENERATED_PREFIX}: 식약처 음식 DB '{chosen['name']}'(분류 세부)를 사용자가 쓰는 '{alias}'(세부분류)로도 찾는다. "
                         + (f"같은 이름 자료 {len(by_name[name])}건 중 대표 자료 지정 표(자료집 값에 맞춘 자료)가 지정한 자료라 가운데 값을 쓰지 않는다."
                            if chosen["id"] in guides and len(by_name[name]) > 1
                            else f"같은 이름 자료 {len(by_name[name])}건의 가운데 값(두 건이면 평균)을 쓴다." if isinstance(median, dict) and len(units) == 1
                            else f"같은 이름 자료 {len(by_name[name])}건이 g·mL로 나뉘어 {chosen['basis_unit']} 자료 {same_unit}건의 가운데 값(두 건이면 평균)을 쓴다."
                            if isinstance(median, dict)
                            else f"같은 이름 자료 {len(by_name[name])}건이 g·mL로 나뉘어 {chosen['basis_unit']} 자료 1건을 쓴다." if len(units) > 1
                            else "같은 이름 자료 1건."),
        }
        if isinstance(median, dict):
            entry["sameNameMedian"] = median
        accepted.append(entry)
    return accepted, excluded, len(rows), len(by_name), mixed


def rendered(entries):
    """참고표 파일의 항목 모양(2칸 들여쓰기)으로"""
    return ",\n".join("\n".join("  " + line for line in json.dumps(entry, ensure_ascii=False, indent=2).split("\n"))
                      for entry in entries)


def entry_blocks(raw):
    """참고표 원문을 최상위 항목 단위 줄 범위로 나눈다(항목은 "  {"로 시작해 "  }" 또는 "  },"로 끝난다)."""
    lines = raw.split("\n")
    blocks, start = [], None
    for index, line in enumerate(lines):
        if line == "  {":
            start = index
        elif line in ("  }", "  },") and start is not None:
            blocks.append((start, index))
            start = None
    return lines, blocks


def manual_text():
    """참고표 파일에서 이 스크립트가 넣은 항목을 뺀 원문. 손으로 넣은 항목은 줄을 그대로 두고, 생성 항목 묶음의 앞과 뒤로 나눠
    돌려준다(#81: 전에는 생성 항목 뒤에 손으로 넣은 항목을 버렸다). 생성 항목이 없으면 뒤쪽은 빈 목록이다.
    돌려주는 값: (앞쪽 원문 "[\n...항목]", 뒤쪽 항목 원문 목록, 손으로 넣은 항목 목록)"""
    raw = REFERENCES.read_text()
    entries = json.loads(raw)
    lines, blocks = entry_blocks(raw)
    if len(blocks) != len(entries):
        raise ValueError(f"참고표 항목 줄을 나누지 못함: 항목 {len(entries)}개, 나눈 덩어리 {len(blocks)}개")
    generated = [index for index, entry in enumerate(entries) if entry.get("basisNote", "").startswith(GENERATED_PREFIX)]
    manual = [entry for entry in entries if not entry.get("basisNote", "").startswith(GENERATED_PREFIX)]

    def text(start, end):
        return "\n".join(lines[start:end + 1]).rstrip(",")

    if not generated:
        return "[\n" + ",\n".join(text(*block) for block in blocks), [], manual
    if generated != list(range(generated[0], generated[-1] + 1)):
        raise ValueError("어순 별칭 항목이 한 묶음으로 이어져 있지 않음")
    before = [text(*block) for block in blocks[:generated[0]]]
    after = [text(*block) for block in blocks[generated[-1] + 1:]]
    return "[\n" + ",\n".join(before), after, manual


OVERRIDES = ROOT / "Scripts/FoodReferenceOverrides.json"


def with_overrides(entries):
    """사람이 값을 정한 어순 별칭 항목의 필드(Scripts/FoodReferenceOverrides.json, #81)를 생성 항목에 합친다.
    basisNoteAppend는 생성된 basisNote 뒤에 붙이고, 그 밖의 필드는 같은 필드를 바꾸거나 basisNote 앞(sameNameMedian은 끝)에 넣는다."""
    overrides = json.loads(OVERRIDES.read_text())["entries"]
    names = {entry["name"] for entry in entries}
    unused = sorted(set(overrides) - names)
    if unused:
        raise ValueError(f"FoodReferenceOverrides.json에 생성되지 않는 이름: {', '.join(unused)}")
    result = []
    for entry in entries:
        override = overrides.get(entry["name"])
        if override is None:
            result.append(entry)
            continue
        merged = dict(entry)
        for key, value in override.items():
            if key == "basisNoteAppend":
                merged["basisNote"] = f"{merged['basisNote']} {value}"
            elif key in merged or key == "sameNameMedian":
                merged[key] = value
            else:
                items = list(merged.items())
                at = next(index for index, (name, _) in enumerate(items) if name == "basisNote")
                merged = dict(items[:at] + [(key, value)] + items[at:])
        result.append(merged)
    return result


def with_manual_medians(raw):
    """손으로 넣은 참고표 항목에 sameNameMedian을 넣거나 고친 원문(D5). 지정 자료가 브랜드 없는 '음식'이고 이름·단위가 같은
    자료가 2건 이상인 항목만. 항목 모양(들여쓰기·필드 순서)은 그대로 두고 sameNameMedian 필드만 끝에 둔다."""
    database = sqlite3.connect(f"file:{DATA / 'FoodCatalog.sqlite'}?mode=ro", uri=True)
    database.row_factory = sqlite3.Row
    lines = raw.split("\n")
    blocks, start = [], None
    for index, line in enumerate(lines):
        if line == "  {":
            start = index
        elif line in ("  }", "  },") and start is not None:
            blocks.append((start, index))
            start = None
    changed = []
    for start, end in reversed(blocks):
        entry = json.loads("\n".join(lines[start:end]) + "\n  }")
        if entry.get("basisNote", "").startswith(GENERATED_PREFIX):
            continue
        # 자료집 영양값(2026-12-08 사용자 결정, #55): sameNameMedian에 guideSource가 있으면 DB 가운데 값이 아니라 외식 영양성분 자료집
        # 100당 영양값을 손으로 적은 것이다. 다시 계산하지 않고 그대로 둔다(검증은 validate_food_references.py).
        if "guideSource" in (entry.get("sameNameMedian") or {}):
            continue
        # 업체 제품 이름 끝말 가운데 값(#65, Scripts/build_suffix_product_references.py가 만든 항목)은 그 스크립트가 계산한다.
        if entry.get("basisNote", "").startswith("제품 이름 끝말 가운데 값(#65)"):
            continue
        # 가운데 값을 다시 계산하지 않기로 한 손으로 넣은 항목(FoodReferenceOverrides.json medianExcluded, #81)은 지금 값 그대로 둔다.
        if entry["name"] in json.loads(OVERRIDES.read_text()).get("medianExcluded", {}):
            continue
        row = database.execute("SELECT * FROM foods WHERE id = ?", (entry["referenceID"],)).fetchone()
        median = None
        # 지정 자료 고정(pinnedReference, 2026-12-07 사용자 결정): 외부 근거에 맞춰 일부러 지정한 자료라 가운데 값을 넣지 않는다.
        if (row is not None and row["brand"] == "" and row["category"] == "음식" and entry.get("pinnedReference") is not True
                and row["id"] not in guide_ids()):
            same = database.execute("SELECT * FROM foods WHERE category = '음식' AND brand = '' AND name = ?", (row["name"],)).fetchall()
            median = same_name_median(same, row["basis_unit"])
        if entry.get("sameNameMedian") == median:
            continue
        body = {key: value for key, value in entry.items() if key != "sameNameMedian"}
        if median is not None:
            body["sameNameMedian"] = median
        text = json.dumps(body, ensure_ascii=False, indent=2).split("\n")
        # 기존 필드 줄은 그대로 두고 sameNameMedian 줄만 다시 쓴다.
        kept = lines[start + 1:end]
        if "sameNameMedian" in entry:
            cut = next(i for i, line in enumerate(kept) if line.startswith('    "sameNameMedian"'))
            kept = kept[:cut]
            kept[-1] = kept[-1].rstrip(",")
        if median is not None:
            kept[-1] += ","
            rendered_median = json.dumps({"sameNameMedian": median}, ensure_ascii=False, indent=2).split("\n")[1:-1]
            kept += ["  " + line for line in rendered_median]
        lines[start + 1:end] = kept
        changed.append(entry["name"])
    return "\n".join(lines), sorted(changed)


def split_names():
    """같은 이름 '음식' 자료(브랜드 없음)가 g·mL로 나뉜 이름과 단위별 가운데 값(합치지 않음, 보고용)."""
    database = sqlite3.connect(f"file:{DATA / 'FoodCatalog.sqlite'}?mode=ro", uri=True)
    database.row_factory = sqlite3.Row
    rows = database.execute("SELECT * FROM foods WHERE category = '음식' AND brand = ''").fetchall()
    by_name = {}
    for row in rows:
        by_name.setdefault(row["name"], []).append(row)
    result = []
    for name, items in sorted(by_name.items()):
        if len({row["basis_unit"] for row in items}) < 2:
            continue

        def middle(unit):
            group = [row for row in items if row["basis_unit"] == unit]
            value = same_name_median(group)
            return (len(group), value["calories"] if isinstance(value, dict) else group[0]["calories"])

        ordered = sorted(items, key=lambda row: (row["calories"], row["id"]))
        half = len(ordered) // 2
        picked = ordered[half:half + 1] if len(ordered) % 2 else ordered[half - 1:half + 1]
        result.append((name, middle("g"), middle("mL"), round(sum(row["calories"] for row in picked) / len(picked), 4)))
    return result


def main(argv):
    accepted, excluded, record_count, name_count, mixed = build()
    command = argv[1] if len(argv) > 1 else "report"
    if command == "mixed":
        for alias, name, units in mixed:
            print(f"{alias}\t{name}\t{'/'.join(units)}")
        return 0
    if command == "split":
        for name, (g_count, g_value), (ml_count, ml_value), merged in split_names():
            print(f"{name}\tg {g_count}건 {g_value}\tmL {ml_count}건 {ml_value}\t합치면 {merged}")
        return 0
    if command == "median":
        database = sqlite3.connect(f"file:{DATA / 'FoodCatalog.sqlite'}?mode=ro", uri=True)
        database.row_factory = sqlite3.Row
        rows = database.execute("SELECT * FROM foods WHERE category = '음식' AND brand = '' AND name = ?", (argv[2],)).fetchall()
        print(json.dumps(same_name_median(rows, argv[3] if len(argv) > 3 else None), ensure_ascii=False))
        return 0
    if command == "json":
        print(json.dumps(accepted, ensure_ascii=False, indent=2))
        return 0
    if command == "excluded":
        for name, alias, reason in excluded:
            print(f"{name}\t{alias}\t{reason}")
        return 0
    if command in ("apply", "check"):
        before, after, manual = manual_text()
        # 손으로 넣은 항목의 가운데 값(D5)은 앞쪽·뒤쪽 원문 모두에서 다시 계산한다.
        before, changed = with_manual_medians(before + "\n]\n")
        before = before[:-len("\n]\n")]
        after_text, changed_after = with_manual_medians("[\n" + ",\n".join(after) + "\n]\n") if after else ("", [])
        changed = sorted(changed + changed_after)
        parts = [part for part in [before[len("[\n"):], rendered(with_overrides(accepted)),
                                   after_text[len("[\n"):-len("\n]\n")] if after else ""] if part]
        text = "[\n" + ",\n".join(parts) + "\n]\n"
        if command == "check":
            same = REFERENCES.read_text() == text
            print("같음" if same else "다름: apply로 다시 만드세요")
            return 0 if same else 1
        json.loads(text)
        REFERENCES.write_text(text)
        print(f"참고표 손으로 넣은 항목 {len(manual)}개 + 어순 별칭 {len(accepted)}개 = {len(manual) + len(accepted)}개")
        print(f"손으로 넣은 항목 가운데 값 넣음·고침 {len(changed)}개: {', '.join(changed)}")
        return 0
    one_space = len(accepted) + len(excluded)
    print(f"브랜드 없는 '음식' 자료 {record_count}건, 고유 이름 {name_count}개, 띄어쓰기 하나인 이름 {one_space}개")
    print(f"별칭 {len(accepted)}개, 뺀 이름 {len(excluded)}개")
    reasons = {}
    for _, _, reason in excluded:
        reasons[reason] = reasons.get(reason, 0) + 1
    print("뺀 이유:", ", ".join(f"{reason} {count}" for reason, count in sorted(reasons.items(), key=lambda item: -item[1])))
    print("별칭 예시:", ", ".join(f"{entry['name']}→{entry['referenceName']}" for entry in accepted[:30]))
    print("뺀 예시:", ", ".join(f"{name}({alias}: {reason})" for name, alias, reason in excluded[:30]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
