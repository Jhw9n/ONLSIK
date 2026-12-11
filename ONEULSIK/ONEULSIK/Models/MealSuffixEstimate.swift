import Foundation

/// 한 끼 메뉴 끝말 묶음 추정(Resource/Data/MealSuffixEstimates.json, 2026-12-11, #71 4d). 생성: Scripts/build_meal_suffix_estimates.py.
/// 이름이 대상 끝말(예: 도시락)로 끝나는 업체 제품을 끝부분(예: 고기도시락)별로 묶은 100g당 가운데 값과 1개 분량(포장 무게 가운데 값).
/// DB 후보가 없는 입력(경로 d)이 끝말로 끝나면 가장 길게 맞는 묶음을 가까운 음식 고르기의 칸으로 보여 준다(고를 때만 기록).
/// 끝말·표시 문구는 JSON에만 둔다.
nonisolated struct MealSuffixEstimate: Sendable {
    /// 정규화한 끝말(FoodReferenceCatalog.normalized, 예: 고기도시락)
    let suffix: String
    /// 묶음 제품 수
    let count: Int
    let per100g: NutritionValues
    /// 1개 분량(g): 포장 무게 가운데 값
    let pieceAmount: Double

    /// 칸 제목(예: "고기도시락 기준 추정")
    var title: String { MealSuffixEstimateCatalog.displayFormat.replacingOccurrences(of: "{suffix}", with: suffix) }

    /// 카드 근거 문구(예: "이름이 '고기도시락'으로 끝나는 제품 80개 가운데 값으로 추정")
    var basisText: String {
        MealSuffixEstimateCatalog.basisFormat
            .replacingOccurrences(of: "{suffix}", with: suffix)
            .replacingOccurrences(of: "{particle}", with: MealEntryItem.directionParticle(suffix))
            .replacingOccurrences(of: "{count}", with: String(count))
    }

    /// 기록 항목. 입력이 g이면 그 무게, 그 밖의 입력(개·인분·수량 없음)은 1개 = 포장 무게 가운데 값 × 수량.
    func item(for input: MealFoodInput) -> MealEntryItem? {
        let byWeight = input.unit == "g"
        let basis = byWeight ? 1 : pieceAmount
        let unit = byWeight ? "g" : "개"
        guard input.quantity > 0, (0.1...10000).contains(basis * input.quantity) else { return nil }
        let food = FoodCatalogItem(
            id: "\(MealSuffixEstimateCatalog.idPrefix)\(suffix)",
            name: input.name,
            servingUnit: unit,
            servingGrams: basis,
            nutrition: per100g * (basis / 100),
            source: "\(MealSuffixEstimateCatalog.sourceTitle) · \(basisText)",
            sourceDate: MealSuffixEstimateCatalog.sourceDate,
            category: "음식",
            productNote: basisText
        )
        var item = MealEntryItem(food: food, servingCount: input.quantity, portionBasis: byWeight ? .entered : .estimated,
                                 nutritionBasis: .similarFood)
        item.productNote = basisText
        if input.omittedQuantity, !byWeight { item.quantityNote = MealEntryItem.assumedQuantityNote(unit: unit) }
        return item.isValid ? item : nil
    }
}

nonisolated enum MealSuffixEstimateCatalog {
    static let idPrefix = "MEALSUFFIX-"

    private struct File: Decodable {
        struct Source: Decodable { let title: String; let version: String }
        struct Values: Decodable { let calories, carbohydrateGrams, proteinGrams, fatGrams: Double }
        struct Group: Decodable {
            let suffix: String
            let count: Int
            let per100g: Values
            let pieceAmount: Double
        }
        let source: Source
        let displayFormat: String
        let basisFormat: String
        let groups: [Group]
    }

    private static let file: File? = {
        guard let url = Bundle.main.url(forResource: "MealSuffixEstimates", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(File.self, from: data)
    }()

    static var displayFormat: String { file?.displayFormat ?? "{suffix}" }
    static var basisFormat: String { file?.basisFormat ?? "{suffix}" }
    static var sourceTitle: String { file?.source.title ?? "" }
    static var sourceDate: String { file?.source.version ?? "" }

    static let entries: [MealSuffixEstimate] = (file?.groups ?? []).compactMap { group in
        let values = group.per100g
        guard group.count > 0, !group.suffix.isEmpty, group.pieceAmount.isFinite, group.pieceAmount > 0,
              [values.calories, values.carbohydrateGrams, values.proteinGrams, values.fatGrams].allSatisfy({ $0.isFinite && $0 >= 0 })
        else { return nil }
        return MealSuffixEstimate(suffix: group.suffix, count: group.count,
            per100g: NutritionValues(calories: values.calories, carbohydrateGrams: values.carbohydrateGrams,
                                     proteinGrams: values.proteinGrams, fatGrams: values.fatGrams),
            pieceAmount: group.pieceAmount)
    }

    /// 입력 이름(공백·기호를 뺀 정규화 이름)의 끝부분과 가장 길게 맞는 묶음. 없으면 nil.
    static func entry(forName name: String) -> MealSuffixEstimate? {
        let key = FoodReferenceCatalog.normalized(name)
        return entries.filter { key.hasSuffix($0.suffix) }.max { $0.suffix.count < $1.suffix.count }
    }

    static func isSuffixFood(_ food: FoodCatalogItem) -> Bool { food.id.hasPrefix(idPrefix) }
}
