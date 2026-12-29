import Foundation

nonisolated struct FoodReference: Decodable, Sendable {
    let name: String
    let aliases: [String]
    let referenceID: String
    let referenceName: String
    let amountUnit: String
    let source: String
    let sourceDate: String
    let estimatedPortions: [String: Double]?
    /// DB 항목의 분류. 없으면 조리 음식("음식")
    let category: String?
    /// 비슷한 음식 확인 질문에 보여줄 화면 문구(선택). 날짜·결정·출처 메모는 넣지 않는다.
    let displayText: String?
    /// 내부 근거(결정 날짜, 출처 메모). 화면에 보여주지 않는다.
    let basisNote: String?
    /// 업체 제품(brand가 있는 레코드)을 기준 자료로 가리킬 수 있는지(선택, 기본 false, 2026-11-24 #43).
    /// true인 항목만 brand 있는 레코드를 referenceID로 쓸 수 있고, 이름·별칭이 맞는 업체명 없는 입력은 제품·비슷한 음식 질문 없이
    /// 그 제품의 영양값과 estimatedPortions 분량으로 기록한다(AIMealEntryService.resolveBrandedReference). 분류는 category로 적는다.
    let allowsBrandedProduct: Bool?
    /// 같은 이름 '음식' 자료(브랜드 없음)가 여러 건일 때의 가운데 값(100g·100mL당, 2026-11-27 사용자 결정, #51).
    /// 100당 열량으로 정렬해 홀수면 가운데 자료, 짝수면 가운데 두 자료의 평균(영양소도 같은 자료로). 단위가 섞인 이름은 없다.
    /// 값은 Scripts/build_dish_order_aliases.py가 음식 DB에서 계산해 넣는다. 앱은 지정 자료의 영양값을 이 값으로 바꿔 쓴다.
    let sameNameMedian: SameNameMedian?
    /// 지정 자료 고정(선택, 기본 false, 2026-12-07 사용자 결정). 외부 근거(외식 영양성분 자료집 등)에 맞춰 같은 이름 자료 중
    /// 특정 자료를 일부러 지정한 항목. 같은 이름 자료의 가운데 값(sameNameMedian, 검색 경로 가운데 값 D5)을 쓰지 않고
    /// 지정 자료의 영양값 그대로 쓴다. 근거는 basisNote에 적는다.
    let pinnedReference: Bool?
    /// 업체명 없이 적었을 때 1인분으로 볼 포장 단위(선택, 2026-12-08 사용자 결정, #57). 예: 라면의 "봉" → "라면 1봉지"는
    /// 제품 질문 대신 1인분(estimatedPortions의 인분 값). 이 항목의 estimatedPortions에 "인분"이 있어야 한다.
    let servingPackageUnits: [String]?
    /// 대체 항목(선택, 기본 false, #61): 이름과 다른 음식의 자료로 대신 계산한다(예: 옻닭 → 닭백숙).
    /// 같은 음식의 다른 이름(별칭)은 질문 없이 기록하고, 대체는 비슷한 음식 질문으로 확인한다. 결정 메모는 basisNote에 적는다.
    let substitute: Bool?
    /// 같은 요리의 g 자료로 바꾸지 않음(선택, 기본 false, 2026-12-16 사용자 결정, #85). 참고표가 mL 자료를 가리키면 앱은 보통
    /// 같은 요리(FoodPortion.sameDishNames)의 g 자료를 대신 쓰는데(AIMealEntryService.gramFood), 켜면 지정 mL 자료와
    /// 같은 이름 가운데 값을 그대로 쓰고 분량은 국물·면 1g=1mL 규칙(VolumeAsWeight)으로 계산한다. mL 지정 자료에만 쓴다.
    let keepVolumeRecord: Bool?
    /// 제품 이름 끝말 가운데 값 항목(#65)의 끝말이 이름과 다르거나 여러 개일 때 그 끝말(선택, #95). 카드 근거 문구에 쓴다.
    let productNameEndings: [String]?

    nonisolated struct SameNameMedian: Decodable, Sendable {
        let count: Int
        let unit: String
        let calories: Double
        let carbohydrates: Double
        let protein: Double
        let fat: Double
        /// 자료집 100당 값일 때 출처(#55·#59). 있으면 DB 가운데 값이 아니라 외식 영양성분 자료집 값이다.
        let guideSource: String?
    }

    var allowsBranded: Bool { allowsBrandedProduct == true }
    var isPinned: Bool { pinnedReference == true }
    var isSubstitute: Bool { substitute == true }
    var keepsVolumeRecord: Bool { keepVolumeRecord == true }
    /// 이름이 음식으로 끝나는 업체 제품 묶음의 가운데 값 항목(#65, Scripts/build_suffix_product_references.py가 만든 항목).
    /// 그 밖의 업체 제품 sameNameMedian은 같은 이름 제품 묶음의 가운데 값이다(#89). 생성 스크립트들과 같은 basisNote 머리말로 구분한다.
    var isSuffixProductMedian: Bool { basisNote?.hasPrefix("제품 이름 끝말 가운데 값(#65)") == true }

    /// 지정 자료에 같은 이름 자료의 가운데 값을 적용한 자료. 지정 자료 그대로가 아니거나(같은 요리 g 자료로 바뀐 경우 등)
    /// 단위가 다르면 그대로 둔다. 이름·출처·분량 정보는 그대로이고 영양값만 바뀐다.
    func applyingSameNameMedian(to food: FoodCatalogItem) -> FoodCatalogItem {
        guard !FoodReferenceCatalog.isPinnedFood(referenceID, reference: self), let median = sameNameMedian, food.id == referenceID, food.amountUnit == median.unit, food.baseAmount > 0 else { return food }
        let scale = food.baseAmount / 100
        var result = FoodCatalogItem(id: food.id, name: food.name, servingUnit: food.servingUnit, servingGrams: food.servingGrams,
            nutrition: NutritionValues(calories: median.calories * scale, carbohydrateGrams: median.carbohydrates * scale,
                                       proteinGrams: median.protein * scale, fatGrams: median.fat * scale),
            servingMilliliters: food.servingMilliliters, brand: food.brand, source: food.source, sourceDate: food.sourceDate,
            category: food.category, packageAmount: food.packageAmount, categoryCode: food.categoryCode)
        result.referencePortionUnit = food.referencePortionUnit
        result.productNote = food.productNote
        return result
    }

    /// 자료집 100g당 값(sameNameMedian.guideSource)을 적용한 자료. 단위가 같으면 applyingSameNameMedian과 같다.
    /// 자료집 값이 g이고 지정 자료가 mL이면(#79) 같은 식품코드의 100g 기준 자료로 바꾼다(대표 분량표의 g 제공량을 쓰게).
    func applyingGuideValue(to food: FoodCatalogItem) -> FoodCatalogItem {
        guard let median = sameNameMedian, median.guideSource != nil, median.unit == "g", food.amountUnit == "mL",
              food.id == referenceID, !FoodReferenceCatalog.isPinnedFood(referenceID, reference: self) else {
            return applyingSameNameMedian(to: food)
        }
        var result = FoodCatalogItem(id: food.id, name: food.name, servingUnit: "g", servingGrams: 100,
            nutrition: NutritionValues(calories: median.calories, carbohydrateGrams: median.carbohydrates,
                                       proteinGrams: median.protein, fatGrams: median.fat),
            brand: food.brand, source: food.source, sourceDate: food.sourceDate,
            category: food.category, packageAmount: food.packageAmount, categoryCode: food.categoryCode)
        result.productNote = food.productNote
        return result
    }

    var names: [String] { [name] + aliases }

    func matches(_ food: FoodCatalogItem) -> Bool {
        food.id == referenceID && food.name == referenceName && food.amountUnit == amountUnit
            && food.source == source && food.sourceDate == sourceDate
            && (food.brand.isEmpty || allowsBranded) && food.category == (category ?? "음식")
    }

    func estimatedAmount(for unit: String, food: FoodCatalogItem) -> Double? {
        guard matches(food), let amount = estimatedPortions?[unit],
              amount.isFinite, (0.1...5000).contains(amount) else { return nil }
        return amount
    }
}

nonisolated enum FoodReferenceCatalog {
    static let entries: [FoodReference] = {
        guard let url = Bundle.main.url(forResource: "FoodReferences", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([FoodReference].self, from: data) else { return [] }
        return entries
    }()

    /// 근거를 남겨 지정한 자료(2026-12-07 사용자 결정): 같은 이름 자료의 가운데 값(D5)보다 지정 자료 값이 우선한다.
    /// - 참고표 지정 자료 고정 항목(pinnedReference)의 지정 자료
    /// - 대표 자료 지정 표(GuideRepresentatives.json, 외식 영양성분 자료집 값에 맞춘 자료)의 지정 자료
    /// 이 자료는 검색 경로 가운데 값도, 참고표 sameNameMedian도 쓰지 않고 자료 값 그대로다.
    static let pinnedFoodIDs: Set<String> = Set(entries.filter(\.isPinned).map(\.referenceID)).union(GuideRepresentativeCatalog.foodIDs)

    /// 지정 자료인지(위 두 근거 중 하나). reference를 주면 그 항목의 pinnedReference도 본다.
    static func isPinnedFood(_ id: String, reference: FoodReference? = nil) -> Bool {
        reference?.isPinned == true || pinnedFoodIDs.contains(id)
    }

    /// pinnedFoodIDs를 SQLite json_each로 넘기는 JSON 배열(검색 경로 가운데 값에서 뺄 자료)
    static let pinnedFoodIDsJSON: String = {
        guard let data = try? JSONEncoder().encode(pinnedFoodIDs.sorted()), let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }()

    /// 이름(정규화 키) → 항목. 같은 키가 여러 항목에 있으면 파일 앞쪽 항목(전과 같은 `first` 규칙).
    /// 참고표가 수백 개라(어순 별칭, #51) 조회마다 모든 이름을 정규화하지 않도록 처음 한 번만 만든다. 결과는 전과 같다.
    private static let entryByKey: [String: FoodReference] = {
        var result: [String: FoodReference] = [:]
        for entry in entries {
            for name in entry.names where result[normalized(name)] == nil {
                result[normalized(name)] = entry
            }
        }
        return result
    }()

    /// 항목마다 정규화한 이름(spellingCandidates용, 항목 순서 그대로)
    private static let normalizedNames: [(entry: FoodReference, keys: [String])] = entries.map { entry in
        (entry, entry.names.map(normalized))
    }

    /// 자료집·외식 메뉴 100g당 값(sameNameMedian.guideSource)을 적용할 참고표(#59·#61). 입력 이름의 참고표가 이 자료를 가리키면
    /// 그 항목만 본다(예: 꼬치 핫도그는 값 없음, 미국식 핫도그는 빵형 메뉴 값). 이름으로 못 찾으면 이 자료를 가리키는 참고표가
    /// 모두 같은 값을 적었을 때만 쓴다(같은 자료를 값 없는 항목과 나눠 쓰면 다른 이름으로 고른 자료에 값을 옮기지 않는다).
    static func guideReference(for food: FoodCatalogItem, name: String) -> FoodReference? {
        if let named = entry(for: name), named.matches(food) {
            return named.sameNameMedian?.guideSource != nil ? named : nil
        }
        let matching = entries.filter { $0.matches(food) }
        guard let first = matching.first, first.sameNameMedian?.guideSource != nil,
              matching.allSatisfy({ $0.sameNameMedian?.guideSource != nil && $0.sameNameMedian?.calories == first.sameNameMedian?.calories })
        else { return nil }
        return first
    }

    /// 이 자료를 같은 요리의 g 자료로 바꾸지 않는지(keepVolumeRecord, #85). 입력 이름의 참고표가 이 자료를 가리키면 그 항목, 아니면
    /// 이 자료를 가리키는 참고표 가운데 하나라도 켜져 있으면 true.
    static func keepsVolumeRecord(_ food: FoodCatalogItem, name: String) -> Bool {
        if let named = entry(for: name), named.matches(food) { return named.keepsVolumeRecord }
        return entries.contains { $0.keepsVolumeRecord && $0.matches(food) }
    }

    static func entry(for name: String) -> FoodReference? {
        entryByKey[normalized(name)]
    }

    /// 비교용 키: 표기 변형(SpellingVariants.json)을 맞추고 소문자·글자·숫자만 남긴다.
    static func normalized(_ text: String) -> String {
        SpellingVariant.standardize(text.precomposedStringWithCompatibilityMapping.lowercased())
            .filter { $0.isLetter || $0.isNumber }
    }

    /// 표기 변형만 표준 표기로 바꾼다(띄어쓰기·기호는 그대로).
    static func standardizedSpelling(_ text: String) -> String {
        SpellingVariant.standardize(text)
    }

    static func queries(for name: String) -> [String] {
        let reference = entry(for: name)
        var queries = [reference?.referenceName ?? name, reference?.name ?? name]
        queries.append(standardizedSpelling(name))
        let compact = normalized(name)
        if compact.hasSuffix("젓갈"), compact != "젓갈" {
            queries.append("\(compact.dropLast(2)) 젓")
        }
        for suffix in ["스파게티", "볶음밥", "순두부찌개", "김치찌개", "된장찌개", "돈가스", "김밥", "칼국수", "미역국", "초밥", "불고기", "덮밥", "찌개", "파스타"] {
            if compact.hasSuffix(suffix), compact.count > suffix.count {
                let dish = suffix == "파스타" ? "스파게티" : suffix
                queries.append("\(dish) \(compact.dropLast(suffix.count))")
                break
            }
        }
        var seen = Set<String>()
        return queries.filter { seen.insert($0).inserted }
    }

    static func spellingCandidates(for name: String) -> [FoodReference] {
        let query = normalized(name)
        guard query.count >= 4 else { return [] }
        return normalizedNames.filter { _, keys in
            keys.contains { key in
                guard key.count >= 4, abs(key.count - query.count) <= 1,
                      !query.hasPrefix(key), !key.hasPrefix(query) else { return false }
                return distance(query, key) == 1
            }
        }.prefix(3).map(\.entry)
    }

    static func similarDishQuery(for name: String) -> String? {
        similarDishIngredients(name)?.sorted().joined(separator: " ")
    }

    static func isSimilarPreparedDish(_ name: String, to candidate: String) -> Bool {
        guard let ingredients = similarDishIngredients(name),
              let candidateIngredients = similarDishIngredients(candidate) else { return false }
        return ingredients == candidateIngredients
    }

    private static func similarDishIngredients(_ name: String) -> Set<String>? {
        var remainder = normalized(name)
        let methods = ["볶음", "조림"].filter { remainder.contains($0) }
        guard methods.count == 1, let method = methods.first else { return nil }
        remainder = remainder.replacingOccurrences(of: method, with: "")
        let ingredients = ["소시지", "어묵", "돼지고기", "소고기", "닭고기", "오징어", "새우", "멸치",
                           "감자", "고구마", "양파", "당근", "양배추", "버섯", "두부", "김치", "가지", "애호박", "마늘", "햄"]
            .sorted { $0.count > $1.count }
        var found = Set<String>()
        while !remainder.isEmpty {
            guard let ingredient = ingredients.first(where: { remainder.hasPrefix($0) }),
                  found.insert(ingredient).inserted else { return nil }
            remainder.removeFirst(ingredient.count)
        }
        return found.count >= 2 ? found : nil
    }

    private static func distance(_ left: String, _ right: String) -> Int {
        let right = Array(right)
        var previous = Array(0...right.count)
        for (leftIndex, leftCharacter) in left.enumerated() {
            var current = [leftIndex + 1]
            for (rightIndex, rightCharacter) in right.enumerated() {
                current.append(min(current[rightIndex] + 1, previous[rightIndex + 1] + 1,
                                   previous[rightIndex] + (leftCharacter == rightCharacter ? 0 : 1)))
            }
            previous = current
        }
        return previous[right.count]
    }
}
