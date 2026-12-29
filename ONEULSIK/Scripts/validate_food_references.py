import json
import math
import re
import sqlite3
import unicodedata
from pathlib import Path


SPELLING = json.loads((Path(__file__).resolve().parents[1] / "ONEULSIK/Resource/Data/SpellingVariants.json").read_text())["entries"]


def normalized(value):
    """앱의 FoodReferenceCatalog.normalized와 같은 규칙(표기 변형은 SpellingVariants.json)."""
    value = unicodedata.normalize("NFKC", value).lower()
    for entry in SPELLING:
        for variant in entry["variants"]:
            value = re.sub(r"\s*".join(map(re.escape, variant.replace(" ", ""))), entry["standard"], value)
    return "".join(character for character in value if character.isalnum())


def allowed_portion_units(root):
    """앱이 받는 개수·용기 단위(AIMealEntryService.swift의 MealFoodInput.units)에서 무게·부피·소량을 뺀 것(#57).
    마리·꼬치·개·잔·컵·팩처럼 새 단위도 같은 목록으로 검사한다."""
    source = (root / "ONEULSIK/Services/AIMealEntryService.swift").read_text()
    match = re.search(r"static let units: Set<String> = \[([^\]]*)\]", source)
    if match is None:
        raise ValueError("Missing MealFoodInput.units")
    units = set(re.findall(r'"([^"]+)"', match.group(1))) - {"g", "mL", "소량"}
    if not units:
        raise ValueError("Empty MealFoodInput.units")
    return units


def validate_piece_weights(folder, units):
    """개당 무게 표(PieceWeights.json, #57): 이름·단위·1~1000g·화면 문구·근거가 있고 이름이 겹치지 않는다."""
    entries = json.loads((folder / "PieceWeights.json").read_text())["entries"]
    seen = {}
    for entry in entries:
        grams = entry.get("grams")
        if (not entry.get("names") or entry.get("unit") not in units or not isinstance(grams, (int, float))
                or not math.isfinite(grams) or not 1 <= grams <= 1000
                or not str(entry.get("displayText", "")).strip() or not str(entry.get("basisNote", "")).strip()):
            raise ValueError(f"Invalid piece weight: {entry.get('names')}")
        # 1인분 개수(servingCount, #57): 1~100개이고 화면 문구(servingDisplayText)와 함께 있어야 한다.
        serving, serving_text = entry.get("servingCount"), str(entry.get("servingDisplayText", "")).strip()
        if (serving is None) != (not serving_text) or (serving is not None and (
                not isinstance(serving, (int, float)) or not math.isfinite(serving) or not 1 <= serving <= 100)):
            raise ValueError(f"Invalid servingCount: {entry.get('names')}")
        for name in entry["names"]:
            key = (normalized(name), entry["unit"])
            if not key[0] or key in seen:
                raise ValueError(f"Conflicting piece weight name: {name}")
            seen[key] = True
    return len(entries)


def validate_kind_questions(folder, database):
    """종류 질문 표(KindQuestions.json, #59): 이름·제목·설명·근거가 있고, 선택지가 2개 이상이며,
    선택지마다 foodNames와 이름(정규화)이 같은 브랜드 없는 g 기준 '음식' 자료가 DB에 있어야 한다. 이름은 겹치지 않는다.
    또는 선택지 이름의 참고표가 foodNames 중 하나를 가리키는 브랜드 없는 g 기준 자료면 된다(앱이 그 자료를 가져옴, #87 견과류)."""
    entries = json.loads((folder / "KindQuestions.json").read_text())["entries"]
    foods = {normalized(row[0]) for row in database.execute(
        "SELECT name FROM foods WHERE brand = '' AND category = '음식' AND basis_unit = 'g'")}
    referenced = {}
    for reference in json.loads((folder / "FoodReferences.json").read_text()):
        row = database.execute("SELECT name FROM foods WHERE id = ? AND brand = '' AND basis_unit = 'g'", (reference["referenceID"],)).fetchone()
        if row:
            for name in [reference["name"]] + reference["aliases"]:
                referenced.setdefault(normalized(name), normalized(row[0]))
    seen = set()
    for entry in entries:
        options = entry.get("options", [])
        key = normalized(entry.get("name", ""))
        if (not key or key in seen or not str(entry.get("title", "")).strip() or not str(entry.get("explanation", "")).strip()
                or not str(entry.get("basisNote", "")).strip() or len(options) < 2):
            raise ValueError(f"Invalid kind question: {entry.get('name')}")
        seen.add(key)
        for option in options:
            names = option.get("foodNames") or []
            by_reference = referenced.get(normalized(option.get("title", ""))) in {normalized(name) for name in names}
            if not str(option.get("title", "")).strip() or not names or not (by_reference or any(normalized(name) in foods for name in names)):
                raise ValueError(f"Invalid kind question option: {entry.get('name')} {option.get('title')}")
    return len(entries)


def main():
    root = Path(__file__).resolve().parents[1]
    folder = root / "ONEULSIK/Resource/Data"
    portion_units = allowed_portion_units(root)
    piece_count = validate_piece_weights(folder, portion_units)
    entries = json.loads((folder / "FoodReferences.json").read_text())
    guide_ids = {item["foodID"] for item in json.loads((folder / "GuideRepresentatives.json").read_text())["entries"]}
    aliases = {}
    with sqlite3.connect(f"file:{folder / 'FoodCatalog.sqlite'}?mode=ro", uri=True) as database:
        database.row_factory = sqlite3.Row
        processed = None  # 정규화한 이름 → 가공식품 자료(같은 이름 업체 제품 가운데 값 검사에서 처음 한 번만 만든다)
        for entry in entries:
            row = database.execute("SELECT * FROM foods WHERE id = ?", (entry["referenceID"],)).fetchone()
            if row is None:
                raise ValueError(f"Missing reference: {entry['name']}")
            for field, column in [("referenceName", "name"), ("amountUnit", "basis_unit"), ("source", "source"), ("sourceDate", "source_date")]:
                if entry[field] != row[column]:
                    raise ValueError(f"Changed reference {entry['name']}: {field}")
            # allowsBrandedProduct(기본 false, #43)가 true인 항목만 업체 제품(brand 있는 레코드)을 가리킬 수 있다(앱의 FoodReference.matches와 같은 규칙).
            allows_branded = entry.get("allowsBrandedProduct", False)
            if not isinstance(allows_branded, bool):
                raise ValueError(f"Invalid allowsBrandedProduct: {entry['name']}")
            if (row["brand"] and not allows_branded) or row["category"] != entry.get("category", "음식"):
                raise ValueError(f"Not a general food of the declared category: {entry['name']}")
            if any(not math.isfinite(row[column]) or row[column] < 0 for column in ("calories", "carbohydrates", "protein", "fat")):
                raise ValueError(f"Invalid nutrition: {entry['name']}")
            # 지정 자료 고정(pinnedReference, 2026-12-07): true/false만, 고정 항목에는 sameNameMedian이 없어야 한다.
            # 대표 자료 지정 표(GuideRepresentatives.json) 자료를 가리키는 항목도 같은 이유로 sameNameMedian이 없어야 한다.
            pinned = entry.get("pinnedReference", False)
            if not isinstance(pinned, bool) or ((pinned or entry["referenceID"] in guide_ids) and "sameNameMedian" in entry):
                raise ValueError(f"Invalid pinnedReference: {entry['name']}")
            # 같은 요리의 g 자료로 바꾸지 않음(keepVolumeRecord, 2026-12-16 사용자 결정, #85): true/false만, mL 지정 자료에만 쓴다.
            # 켜면 앱이 참고표 지정 mL 자료를 같은 요리의 g 자료(gramFood)로 바꾸지 않는다.
            keep_volume = entry.get("keepVolumeRecord", False)
            if not isinstance(keep_volume, bool) or (keep_volume and entry["amountUnit"] != "mL"):
                raise ValueError(f"Invalid keepVolumeRecord: {entry['name']}")
            # 같은 이름 '음식' 자료의 가운데 값(#51, D5): 지정 자료와 이름·기준 단위가 같은 자료로 음식 DB에서 다시 계산해 같아야 한다.
            # 자료집 영양값(2026-12-08 사용자 결정, #55): guideSource가 있는 sameNameMedian은 DB 가운데 값이 아니라 자료집 100당 값이다.
            # 단위가 지정 자료와 같고(지정 자료가 mL이면 자료집 g 값도 허용, #79: 앱이 100g 기준 자료로 바꿔 대표 분량표의 g 제공량으로 계산),
            # 영양값이 유한한 0 이상이고, 출처 문구가 있어야 한다.
            guide = entry.get("sameNameMedian", {}).get("guideSource") if isinstance(entry.get("sameNameMedian"), dict) else None
            if guide is not None:
                median = entry["sameNameMedian"]
                if (not isinstance(guide, str) or not guide.strip()
                        or (median["unit"] != entry["amountUnit"] and (median["unit"], entry["amountUnit"]) != ("g", "mL"))
                        or any(not isinstance(median[column], (int, float)) or not math.isfinite(median[column]) or median[column] < 0
                               for column in ("calories", "carbohydrates", "protein", "fat"))):
                    raise ValueError(f"Invalid guide nutrition: {entry['name']}")
            elif entry.get("basisNote", "").startswith("제품 이름 끝말 가운데 값(#65)"):
                # 업체 제품 이름 끝말 가운데 값(#65): 이름이 음식으로 끝나는 업체 제품 묶음의 가운데 값. 생성 스크립트로 다시 계산해 같아야 한다.
                from build_suffix_product_references import build as build_suffix
                expected_entry = next((item for item in build_suffix()[0] if item["name"] == entry["name"]), None)
                if expected_entry is None or entry != expected_entry or entry.get("allowsBrandedProduct") is not True:
                    raise ValueError(f"Invalid suffix product median: {entry['name']}")
            elif "sameNameMedian" in entry and entry.get("allowsBrandedProduct") is True and row["category"] == "가공식품":
                # 같은 이름 업체 제품 묶음의 가운데 값(#89, 예: 에그타르트): 앱 검색 경로의 같은 이름 제품 가운데 값
                # (AIMealEntryService.medianSameNameProduct)과 같은 규칙으로 다시 계산해 같아야 한다. 이름이 항목 이름과 같은(정규화) 가공식품,
                # 많은 단위(g·mL, 같으면 g) 묶음을 100당 열량·식품코드 순으로 정렬해 홀수면 가운데, 짝수면 가운데 둘의 평균.
                # count는 두 단위를 합친 같은 이름 제품 수, 지정 자료는 가운데(짝수면 낮은 쪽) 제품, ids는 값에 쓴 제품.
                if processed is None:
                    processed = {}
                    for item in database.execute("SELECT * FROM foods WHERE category = '가공식품'"):
                        processed.setdefault(normalized(item["name"]), []).append(item)
                same = processed.get(normalized(entry["name"]), [])
                grams = [item for item in same if item["basis_unit"] == "g"]
                milliliters = [item for item in same if item["basis_unit"] == "mL"]
                ordered = sorted(milliliters if len(milliliters) > len(grams) else grams, key=lambda item: (item["calories"], item["id"]))
                lower = (len(ordered) - 1) // 2
                picked = ordered[lower:lower + 2] if len(ordered) % 2 == 0 else ordered[lower:lower + 1]
                median = entry["sameNameMedian"]
                if (len(same) < 2 or not picked or picked[0]["id"] != entry["referenceID"] or median["unit"] != entry["amountUnit"]
                        or median["count"] != len(same) or median.get("ids") != [item["id"] for item in picked]
                        or any(abs(median[column] - round(sum(item[column] for item in picked) / len(picked), 4)) > 1e-6
                               for column in ("calories", "carbohydrates", "protein", "fat"))):
                    raise ValueError(f"Invalid same-name product median: {entry['name']}")
            elif "sameNameMedian" in entry:
                same = database.execute(
                    "SELECT * FROM foods WHERE category = '음식' AND brand = '' AND name = ? AND basis_unit = ?",
                    (row["name"], row["basis_unit"])).fetchall()
                units = {item["basis_unit"] for item in same}
                ordered = sorted(same, key=lambda item: (item["calories"], item["id"]))
                middle = len(ordered) // 2
                picked = ordered[middle:middle + 1] if len(ordered) % 2 else ordered[middle - 1:middle + 1]
                median = entry["sameNameMedian"]
                expected = {column: round(sum(item[column] for item in picked) / len(picked), 4)
                            for column in ("calories", "carbohydrates", "protein", "fat")}
                if (len(same) < 2 or len(units) != 1 or median["unit"] != entry["amountUnit"] or median["count"] != len(same)
                        or any(abs(median[column] - value) > 1e-6 for column, value in expected.items())):
                    raise ValueError(f"Invalid sameNameMedian: {entry['name']}")
            # 카드 문구에 보일 제품 이름 끝말(productNameEndings, #95): 제품 이름 끝말 묶음(#65) 항목에만 쓴다(값은 위에서 생성 스크립트와 비교).
            if "productNameEndings" in entry and not entry.get("basisNote", "").startswith("제품 이름 끝말 가운데 값(#65)"):
                raise ValueError(f"Invalid productNameEndings: {entry['name']}")
            # 대체 항목(substitute, #61): true/false만. true면 이름과 다른 음식 자료라 연결 자료 이름이 입력 이름과 달라야 하고,
            # basisNote에 결정 메모(날짜와 '결정', '대체')가 있어야 한다. 별칭(같은 음식의 다른 이름)에는 쓰지 않는다.
            substitute = entry.get("substitute", False)
            if not isinstance(substitute, bool):
                raise ValueError(f"Invalid substitute: {entry['name']}")
            if substitute:
                note = entry.get("basisNote", "")
                if (not re.search(r"\d{4}-\d{2}-\d{2}", note) or "결정" not in note or "대체" not in note
                        or normalized(entry["name"]) == normalized(entry["referenceName"])):
                    raise ValueError(f"Substitute without decision note: {entry['name']}")
            # 소량(조금·약간)은 개수 단위가 아니라 portion_units에서 뺐지만, 참고표가 그 음식의 '조금' 분량을 정할 때는 쓴다(#87, 예: 견과류 30g).
            for unit, amount in entry.get("estimatedPortions", {}).items():
                if unit not in portion_units | {"소량"} or not isinstance(amount, (int, float)) or not math.isfinite(amount) or not 0.1 <= amount <= 5000:
                    raise ValueError(f"Invalid estimated portion: {entry['name']}")
            # 1인분으로 볼 포장 단위(servingPackageUnits, #57): 앱 단위이고, estimatedPortions에 인분이 있어야 한다.
            serving_units = entry.get("servingPackageUnits", [])
            if (not isinstance(serving_units, list) or any(unit not in portion_units for unit in serving_units)
                    or (serving_units and "인분" not in entry.get("estimatedPortions", {}))):
                raise ValueError(f"Invalid servingPackageUnits: {entry['name']}")
            for alias in [entry["name"], *entry["aliases"]]:
                key = normalized(alias)
                if not key or (key in aliases and aliases[key] != entry["name"]):
                    raise ValueError(f"Conflicting alias: {alias}")
                aliases[key] = entry["name"]
    print(f"Validated {len(entries)} references and {len(aliases)} normalized names; source records unchanged.")
    print(f"Validated {piece_count} piece weights; portion units: {', '.join(sorted(portion_units))}")
    with sqlite3.connect(f"file:{folder / 'FoodCatalog.sqlite'}?mode=ro", uri=True) as database:
        print(f"Validated {validate_kind_questions(folder, database)} kind questions")
    # 정식·백반 나누기(MealSetSplits.json, #73 4e): 함께 넣는 밥 이름이 참고표 이름·별칭으로 바로 연결되고, 단위가 앱 단위여야 한다.
    splits = json.loads((folder / "MealSetSplits.json").read_text())
    rice = splits["rice"]
    if (normalized(rice["name"]) not in aliases or rice["unit"] not in portion_units
            or not isinstance(rice["quantity"], (int, float)) or not 0.1 <= rice["quantity"] <= 10
            or not splits["targets"] or any(not normalized(target) for target in splits["targets"])
            or "{input}" not in splits["noteFormat"]):
        raise ValueError(f"Invalid MealSetSplits.json: {rice}")
    print(f"Validated meal set splits: {', '.join(splits['targets'])} → {rice['name']}({aliases[normalized(rice['name'])]}) {rice['quantity']}{rice['unit']}")


if __name__ == "__main__":
    main()
