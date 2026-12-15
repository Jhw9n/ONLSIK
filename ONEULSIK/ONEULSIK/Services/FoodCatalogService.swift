import Foundation
import SQLite3

struct FoodCatalogService {
    private static let database = FoodCatalogDatabase(
        url: Bundle.main.url(forResource: "FoodCatalog", withExtension: "sqlite")
    )

    func search(query: String) async throws -> [FoodCatalogItem] {
        let span = MealPerformance.begin("db.search")
        defer { span?.finish() }
        return try await Self.database.search(query: query).filter(FoodCatalogQuality.isUsable)
    }

    /// 정규화 이름 가운데 같은 이름 '음식' 자료(업체 없음, 쓸 수 있는 자료)가 있는 것(#75 4f). 이름 열(name_key) 정확 일치 한 번으로 본다.
    func dishNameKeys(in keys: [String]) async throws -> Set<String>? {
        guard !keys.isEmpty else { return [] }
        let span = MealPerformance.begin("db.dishNames")
        defer { span?.finish() }
        let foods = try await Self.database.dishes(nameKeys: keys).filter(FoodCatalogQuality.isUsable)
        return Set(foods.map { FoodReferenceCatalog.normalized($0.name) })
    }

    func food(id: String) async throws -> FoodCatalogItem? {
        let span = MealPerformance.begin("db.lookup")
        defer { span?.finish() }
        guard let food = try await Self.database.food(id: id), FoodCatalogQuality.isUsable(food) else { return nil }
        return food
    }

    static let previewFood = FoodCatalogItem(
        id: "preview-rice",
        name: "쌀밥",
        servingUnit: "회",
        servingGrams: 100,
        nutrition: NutritionValues(
            calories: 166,
            carbohydrateGrams: 37.33,
            proteinGrams: 3.36,
            fatGrams: 0.32
        )
    )
}

private actor FoodCatalogDatabase {
    private let url: URL?
    private let resultLimit = 100
    private let cacheLimit = 64
    private var connection: CatalogConnection?
    private var cache: [String: [FoodCatalogItem]] = [:]
    private var cacheOrder: [String] = []
    private let columns = "id, name, brand, basis_unit, calories, carbohydrates, protein, fat, source, source_date, category, package_amount, package_unit, category_code"

    init(url: URL?) {
        self.url = url
    }

    func search(query: String) throws -> [FoodCatalogItem] {
        try Task.checkCancellation()
        let key = "search:" + query
        if let cached = cachedFoods(for: key) { return cached }
        var foods: [FoodCatalogItem] = []
        var seen = Set<String>()
        // 대표 분량표의 같은 행 이름(별칭)으로 지정 자료가 있으면 그 DB 이름을 먼저 찾아 첫 일반 음식 후보로 둔다.
        var terms = FoodReferenceCatalog.queries(for: query)
        if let alias = guideAlias(for: query) {
            terms = [alias.name] + terms.filter { $0 != alias.name }
        }
        for term in terms {
            foods += try searchExact(query: term, preferredID: preferredID(for: query))
                .filter { seen.insert($0.id).inserted }
        }
        if foods.isEmpty {
            for reference in FoodReferenceCatalog.spellingCandidates(for: query) {
                foods += try searchExact(query: reference.referenceName, preferredID: reference.referenceID)
                    .filter { seen.insert($0.id).inserted }
            }
        }
        // 일반 음식이 하나도 없으면 앞쪽 수식어(FoodModifiers.json)를 떼고 다시 찾아 뒤에 붙인다.
        if !foods.contains(where: { $0.brand.isEmpty && $0.category != "가공식품" }),
           let stripped = FoodModifierCatalog.stripped(query) {
            var related: [FoodCatalogItem] = []
            for term in FoodReferenceCatalog.queries(for: stripped.base) {
                related += try searchExact(query: term, preferredID: preferredID(for: stripped.base))
                    .filter { seen.insert($0.id).inserted }
            }
            // 수식어 규칙(FoodModifiers.json) 순서로 다시 정렬한다. 같은 순위 안에서는 검색 순서를 유지한다.
            foods += related.enumerated().sorted { left, right in
                let leftRank = stripped.rank(left.element), rightRank = stripped.rank(right.element)
                return leftRank != rightRank ? leftRank < rightRank : left.offset < right.offset
            }.map(\.element)
        }
        try Task.checkCancellation()
        let result = Array(foods.groupedByMajorityCategory(sameNameAs: query).prefix(resultLimit))
        cacheFoods(result, for: key)
        return result
    }

    func dishes(nameKeys: [String]) throws -> [FoodCatalogItem] {
        try Task.checkCancellation()
        let marks = Array(repeating: "?", count: nameKeys.count).joined(separator: ", ")
        return try execute("SELECT \(columns) FROM foods WHERE brand = '' AND category = '음식' "
            + "AND \(SpellingVariant.databaseKeyExpression("name_key")) IN (\(marks))", parameters: nameKeys)
    }

    func food(id: String) throws -> FoodCatalogItem? {
        try Task.checkCancellation()
        let key = "id:" + id
        if let cached = cachedFoods(for: key) { return cached.first }
        let foods = try execute("SELECT \(columns) FROM foods WHERE id = ? LIMIT 1", parameters: [id])
        try Task.checkCancellation()
        cacheFoods(foods, for: key)
        return foods.first
    }

    private func cachedFoods(for key: String) -> [FoodCatalogItem]? {
        guard let foods = cache[key] else { return nil }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        MealPerformance.begin("db.cacheHit")?.finish()
        return foods
    }

    private func cacheFoods(_ foods: [FoodCatalogItem], for key: String) {
        cache[key] = foods
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        if cacheOrder.count > cacheLimit {
            cache.removeValue(forKey: cacheOrder.removeFirst())
        }
    }

    /// 데이터 파일(FoodReferences.json, DrinkReferences.json)이 지정한 대표 일반 항목.
    /// 업체 제품을 가리키는 참고표 항목(allowsBrandedProduct, #43)은 일반 항목이 아니라 검색 화면 순서에 쓰지 않는다.
    private func preferredID(for query: String) -> String? {
        FoodReferenceCatalog.entry(for: query).flatMap { $0.allowsBranded ? nil : $0.referenceID }
            ?? DrinkReferenceCatalog.entry(for: query)?.generalReferenceID
            ?? guideAlias(for: query)?.foodID
    }

    /// 대표 분량표 별칭으로 찾은 자료집 지정 자료. 참고표 이름이면 참고표 지정이 우선하므로 쓰지 않는다.
    private func guideAlias(for query: String) -> GuideRepresentativeCatalog.Entry? {
        guard FoodReferenceCatalog.entry(for: query) == nil else { return nil }
        return GuideRepresentativeCatalog.entry(forName: query)
    }

    private func searchExact(query: String, preferredID: String?) throws -> [FoodCatalogItem] {
        try Task.checkCancellation()

        var terms = query.split(whereSeparator: \.isWhitespace)
            .map { normalized(String($0)) }
            .filter { !$0.isEmpty }
        if terms.count == 1, let name = terms.first {
            for dish in ["김밥", "볶음밥", "찌개", "칼국수"] where name.hasSuffix(dish) && name != dish {
                terms = [String(name.dropLast(dish.count)), dish]
                break
            }
        }
        let priority = "CASE WHEN category = '가공식품' OR brand != '' THEN 2 ELSE priority END"
        // 표기 변형(SpellingVariants.json databaseKey, #83)을 맞춘 DB 이름
        let nameKey = SpellingVariant.databaseKeyExpression("name_key")
        let brandKey = SpellingVariant.databaseKeyExpression("brand_key")
        let isGeneralFood = "brand = '' AND category != '가공식품'"
        let nutritionKey = ["calories", "carbohydrates", "protein", "fat"]
            .map { "CASE WHEN \(isGeneralFood) THEN NULL ELSE \($0) END" }
            .joined(separator: ", ")
        // 가운데 값(D5) 대상: 브랜드 없는 '음식' 자료(원재료·가공식품·업체 제품은 그대로)
        let isSameNameDish = "brand = '' AND category = '음식'"
        let selectedColumns = columns.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.map { column in
            ["calories", "carbohydrates", "protein", "fat"].contains(column)
                ? "COALESCE(medians.\(column), matches.\(column)) AS \(column)" : "matches.\(column)"
        }.joined(separator: ", ")
        var filter = ""
        var parameters: [String] = []
        if !terms.isEmpty {
            filter = " WHERE (" + terms.map { _ in "(\(nameKey) LIKE ? OR \(brandKey) LIKE ?)" }.joined(separator: " AND ") + ")"
            for term in terms {
                parameters += ["%\(term)%", "%\(term)%"]
            }
            if let reversed = reversedDishName(normalized(query)) {
                filter += " OR \(nameKey) LIKE ?"
                parameters.append("%\(reversed)%")
            }
        }
        var sql = """
            WITH matches AS (
                SELECT \(columns), \(nameKey) AS search_name, \(priority) AS display_priority,
                    ROW_NUMBER() OVER (
                        PARTITION BY \(nameKey), \(brandKey), basis_unit,
                            CASE WHEN \(isGeneralFood) THEN 0 ELSE 1 END, \(nutritionKey)
                        ORDER BY CASE WHEN id = ? THEN 0 WHEN id IN (SELECT value FROM json_each(?)) THEN 1 ELSE 2 END,
                            \(priority), source_date DESC, id
                    ) AS duplicate_rank
                FROM foods\(filter)
            ),
            ranked AS (
                SELECT search_name AS median_name, basis_unit AS median_unit,
                    calories AS median_calories, carbohydrates AS median_carbohydrates, protein AS median_protein, fat AS median_fat,
                    ROW_NUMBER() OVER (PARTITION BY search_name, basis_unit ORDER BY calories, id) AS median_rank,
                    COUNT(*) OVER (PARTITION BY search_name, basis_unit) AS median_count
                FROM matches WHERE \(isSameNameDish)
            ),
            medians AS (
                SELECT median_name, median_unit,
                    ROUND(AVG(median_calories), 4) AS calories, ROUND(AVG(median_carbohydrates), 4) AS carbohydrates,
                    ROUND(AVG(median_protein), 4) AS protein, ROUND(AVG(median_fat), 4) AS fat
                FROM ranked
                WHERE median_count >= 2 AND median_rank IN ((median_count + 1) / 2, (median_count + 2) / 2)
                GROUP BY median_name, median_unit
            )
            SELECT \(selectedColumns) FROM matches
            LEFT JOIN medians ON \(isSameNameDish) AND median_name = search_name AND median_unit = basis_unit
                AND matches.id NOT IN (SELECT value FROM json_each(?))
            WHERE duplicate_rank = 1
            """
        // 같은 이름·단위 자료 중 남길 하나: 참고표 지정(preferredID) > 대표 자료 지정 표(GuideRepresentatives.json)
        // > priority > 최신 기준일 > 식품코드. 일반 음식은 기준일이 모두 같아 지정이 없으면 식품코드 순으로 정해진다.
        // 남긴 자료가 브랜드 없는 '음식'이고 같은 이름·같은 기준 단위(g끼리, mL끼리) '음식' 자료가 2건 이상이면 영양값은
        // 그 묶음의 가운데 값이다(2026-12-07 사용자 결정 D5, 참고표 sameNameMedian과 같은 규칙): 100당 열량, 식품코드 순으로
        // 정렬해 홀수면 가운데 자료, 짝수면 가운데 두 자료의 평균(탄수화물·단백질·지방도 같은 자료로). 식품코드·이름·출처는 남긴 자료 그대로다.
        // 근거를 남겨 지정한 자료(참고표 pinnedReference, 대표 자료 지정 표 GuideRepresentatives.json)는 가운데 값을 쓰지 않고
        // 그 자료 값 그대로다(FoodReferenceCatalog.pinnedFoodIDs).
        parameters.insert(contentsOf: [preferredID ?? "", GuideRepresentativeCatalog.foodIDsJSON], at: 0)
        // 근거를 남겨 지정한 자료(참고표 pinnedReference, GuideRepresentatives.json)는 가운데 값으로 바꾸지 않는다(2026-12-07 사용자 결정).
        parameters.append(FoodReferenceCatalog.pinnedFoodIDsJSON)
        if !terms.isEmpty {
            // 이름 일치 순위: 전체 일치 > 쉼표로 나뉜 이름 조각 일치(예: "증류주, 소주, 희석식") >
            // 첫 단어 일치(예: "만두 군만두"의 "만두") > 접두사(예: "만두국") > 조각 접두사 >
            // 그 밖의 부분 일치(예: "채소 주스"의 "소주"). 이름 길이는 같은 순위 안에서만 본다.
            let segments = "(',' || REPLACE(name, ' ', '') || ',')"
            sql += """
                 ORDER BY CASE WHEN id = ? THEN 0 ELSE 1 END, display_priority,
                    CASE WHEN search_name IN (?, ?, ?) THEN 0 WHEN \(segments) LIKE ? THEN 1 WHEN name LIKE ? THEN 2
                         WHEN search_name LIKE ? THEN 3 WHEN \(segments) LIKE ? THEN 4 ELSE 5 END,
                    CASE WHEN category = '원재료성 식품' THEN 0 ELSE 1 END, length(name), name, source_date DESC, id
                """
            parameters.append(preferredID ?? "")
            let fullQuery = normalized(query)
            // 순위 기준(쉼표 조각 일치, 첫 단어 일치)도 검색 조건과 같은 표기 정규화를 쓴다(예: 계란 → 달걀).
            let compactQuery = normalized(query)
            parameters += [fullQuery, fullQuery + "생것", reversedDishName(fullQuery) ?? fullQuery,
                           "%,\(compactQuery),%", "\(compactQuery) %", "\(fullQuery)%", "%,\(compactQuery)%"]
        } else {
            sql += " ORDER BY display_priority, name, source_date DESC, id"
        }
        sql += " LIMIT \(resultLimit)"

        return try execute(sql, parameters: parameters)
    }

    private func execute(_ sql: String, parameters: [String]) throws -> [FoodCatalogItem] {
        try Task.checkCancellation()
        let span = MealPerformance.begin("db.query")
        defer { span?.finish() }
        if connection == nil {
            guard let url else { throw CatalogError.unavailable }
            let opening = MealPerformance.begin("db.open")
            defer { opening?.finish() }
            connection = try CatalogConnection(url: url)
        }
        guard let database = connection?.handle else { throw CatalogError.unavailable }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw CatalogError.unavailable
        }
        defer { sqlite3_finalize(statement) }
        for (index, parameter) in parameters.enumerated() {
            let result = parameter.withCString {
                sqlite3_bind_text(statement, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard result == SQLITE_OK else { throw CatalogError.unavailable }
        }

        var foods: [FoodCatalogItem] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            try Task.checkCancellation()
            let isVolume = string(statement, column: 3) == "mL"
            // 제품 총중량은 영양 기준 단위(g/mL)와 같은 단위일 때만 쓴다.
            let packageAmount = sqlite3_column_double(statement, 11)
            let packageUnit = string(statement, column: 12).lowercased()
            let usesPackage = packageAmount.isFinite && packageAmount > 0 && packageUnit == (isVolume ? "ml" : "g")
            foods.append(FoodCatalogItem(
                id: string(statement, column: 0),
                name: string(statement, column: 1),
                servingUnit: "회",
                servingGrams: isVolume ? 0 : 100,
                nutrition: NutritionValues(
                    calories: sqlite3_column_double(statement, 4),
                    carbohydrateGrams: sqlite3_column_double(statement, 5),
                    proteinGrams: sqlite3_column_double(statement, 6),
                    fatGrams: sqlite3_column_double(statement, 7)
                ),
                servingMilliliters: isVolume ? 100 : 0,
                brand: string(statement, column: 2),
                source: string(statement, column: 8),
                sourceDate: string(statement, column: 9),
                category: string(statement, column: 10),
                packageAmount: usesPackage ? packageAmount : 0,
                categoryCode: sqlite3_column_type(statement, 13) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 13))
            ))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw CatalogError.unavailable }
        return foods
    }

    private func normalized(_ value: String) -> String {
        FoodReferenceCatalog.normalized(value)
    }

    private func reversedDishName(_ name: String) -> String? {
        for dish in ["김밥", "볶음밥", "찌개", "칼국수"] where name.hasSuffix(dish) && name != dish {
            return dish + name.dropLast(dish.count)
        }
        return nil
    }

    private func string(_ statement: OpaquePointer?, column: Int32) -> String {
        guard let value = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: value)
    }

    private enum CatalogError: Error {
        case unavailable
    }

    private final class CatalogConnection {
        let handle: OpaquePointer

        init(url: URL) throws {
            var database: OpaquePointer?
            guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  let database else {
                sqlite3_close(database)
                throw CatalogError.unavailable
            }
            handle = database
        }

        deinit { sqlite3_close(handle) }
    }
}
