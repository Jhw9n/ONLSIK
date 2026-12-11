import Foundation

enum MealPortionBasis: String {
    case recorded
    case representative
    case estimated
    case entered
    /// 가공식품 원본의 제품 총중량(식품중량) × 개수
    case package
    /// 온디바이스 모델이 추정한 분량(근거 데이터 없음)
    case aiEstimated

    var label: String? {
        switch self {
        case .package: "제품 총중량 기준"
        case .aiEstimated: "AI 추정"
        default: nil
        }
    }
}

enum MealNutritionBasis: String {
    case database
    case similarFood
    case estimated
}

struct MealEntryItem: Identifiable {
    let id: UUID
    let food: FoodCatalogItem
    let servingCount: Double
    var scale: Double = 1
    let portionBasis: MealPortionBasis
    let nutritionBasis: MealNutritionBasis
    /// 수량을 적지 않아 기본값으로 가정했을 때 카드에 보여줄 안내(화면 문구). 기록에는 저장하지 않는다.
    var quantityNote: String?
    /// mL 기준 국물·면 항목에 g 대표 분량을 같은 숫자의 mL로 계산했을 때의 안내(VolumeAsWeight.json displayText). 기록에는 저장하지 않는다.
    var volumeNote: String?
    /// 대표 분량의 출처 안내(예: DishServings.json displayText "식약처 음식 DB 1인분 중량 기준", #43). 기록에는 저장하지 않는다.
    var portionNote: String?
    /// 업체 제품 값으로 기록했을 때 어느 제품 기준인지(ProductBasisText, #61 D4). 기록에는 저장하지 않는다.
    var productNote: String?
    /// 정식·백반을 나눠 넣은 밥 항목의 안내(MealSetSplits.json noteFormat, #73 4e). 기록에는 저장하지 않는다.
    var setMealNote: String?

    init(id: UUID = UUID(), food: FoodCatalogItem, servingCount: Double, portionBasis: MealPortionBasis = .recorded, nutritionBasis: MealNutritionBasis = .database) {
        self.id = id
        self.food = food
        self.servingCount = servingCount
        self.portionBasis = portionBasis
        self.nutritionBasis = nutritionBasis
    }

    var count: Double { servingCount * scale }
    var nutrition: NutritionValues { food.nutrition(for: count) }
    /// 화면에 보이는 음식별 열량(정수 반올림). 합계도 이 값을 더해 보여준다.
    var displayedCalories: Int { Int(nutrition.calories.rounded()) }
    var usesWeight: Bool { food.servingUnit == "g" || food.servingUnit == "mL" }
    var quantityUnit: String { usesWeight ? food.amountUnit : food.servingUnit }
    var quantity: Double { usesWeight ? food.baseAmount * count : count }
    var quantityStep: Double { usesWeight ? 10 : 0.5 }
    /// 분량 숫자 표시 방식(MealAmountDisplay, #43): 음식 DB mL 자료의 고체 음식은 숨기고, 국물·면은 g으로 보인다.
    var amountDisplayStyle: MealAmountDisplay.Style {
        MealAmountDisplay.style(foodID: food.id, name: food.name, servingUnit: food.servingUnit,
                                usesMilliliters: food.amountUnit == "mL", isEntered: portionBasis == .entered)
    }
    var basisDescription: String? {
        // 무게(g·mL)로 적은 카드는 분량 안내 없이 제품 기준만 보여준다(#61).
        if usesWeight { return [productNote, setMealNote].compactMap { $0 }.joined(separator: " · ").nilIfEmpty }
        guard food.baseAmount > 0 else { return [productNote, setMealNote].compactMap { $0 }.joined(separator: " · ").nilIfEmpty }
        let amount = MealAmountDisplay.amountText(food.baseAmount * count, unit: food.amountUnit, style: amountDisplayStyle).map { "약 \($0)" }
        let reference = portionBasis == .representative && !food.referencePortionUnit.isEmpty
            && food.referencePortionUnit != food.servingUnit ? "대표 분량 1\(food.referencePortionUnit) 기준" : nil
        // 기본값 안내는 처음 가정한 수량 그대로일 때만 보여준다(± 버튼으로 바꾸면 숨김).
        let note = abs(scale - 1) < 0.000_001 ? quantityNote : nil
        // 분량 안내 다음, 기본값 안내 앞에 "영양값은 ○○ 제품 기준"을 둔다(분량 문장과 영양값 문장을 나눠 자연스럽게 이어지게).
        let parts = [amount, reference, portionNote, portionBasis.label, volumeNote, productNote, note, setMealNote].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 수량을 적지 않아 1단위로 가정했을 때의 화면 문구. 예: "수량이 없어서 1인분으로 가정했어요"
    static func assumedQuantityNote(unit: String) -> String {
        "수량이 없어서 1\(unit)\(directionParticle(unit)) 가정했어요"
    }

    /// "으로"/"로": 받침이 없거나 ㄹ 받침이면 "로"
    static func directionParticle(_ word: String) -> String {
        guard let last = word.unicodeScalars.last, (0xAC00...0xD7A3).contains(last.value) else { return "로" }
        let final = (last.value - 0xAC00) % 28
        return final == 0 || final == 8 ? "로" : "으로"
    }
    var amountDescription: String {
        if food.servingUnit == "g" || food.servingUnit == "mL" {
            return "\((food.baseAmount * count).formatted(.number.precision(.fractionLength(0...1))))\(food.amountUnit)"
        }
        return "\(count.formatted(.number.precision(.fractionLength(0...2))))\(food.servingUnit)"
    }

    var isValid: Bool {
        !food.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && count.isFinite && count > 0 && count <= 10000
            && food.servingGrams.isFinite && food.servingGrams >= 0
            && food.servingMilliliters.isFinite && food.servingMilliliters >= 0
            && (!usesWeight || food.baseAmount > 0)
            && [nutrition.calories, nutrition.carbohydrateGrams, nutrition.proteinGrams, nutrition.fatGrams]
                .allSatisfy { $0.isFinite && $0 >= 0 }
    }

    init?(record: MealRecord) {
        guard record.servingCount.isFinite, record.servingCount > 0 else { return nil }
        self.init(
            food: FoodCatalogItem(
                id: record.foodID,
                name: record.foodName,
                servingUnit: record.servingUnit,
                servingGrams: record.servingGrams,
                nutrition: record.nutritionValues * (1 / record.servingCount),
                servingMilliliters: record.servingMilliliters,
                source: record.nutritionSource
            ),
            servingCount: record.servingCount,
            portionBasis: MealPortionBasis(rawValue: record.portionBasisRawValue) ?? .recorded,
            nutritionBasis: MealNutritionBasis(rawValue: record.nutritionBasisRawValue) ?? .database
        )
        guard isValid else { return nil }
    }
}

struct RecentMealEntry: Identifiable {
    let id: UUID = UUID()
    let items: [MealEntryItem]
    /// 최근 먹은 식사 제목. 음식 사이는 ", "로 잇는다(#47). 기록 이름 안의 " · "(이전 기록의 업체명 등)와 헷갈리지 않게 한다.
    /// 이 문자열을 다시 해석하는 곳은 없다(다시 기록하기는 items를 쓴다).
    var title: String { items.map(\.food.name).joined(separator: ", ") }

    static func grouped(from records: [MealRecord], calendar: Calendar = .current) -> [RecentMealEntry] {
        struct MealKey: Hashable {
            let day: Date
            let mealType: String
        }

        let groups = Dictionary(grouping: records) {
            MealKey(day: calendar.startOfDay(for: $0.recordedAt), mealType: $0.mealTypeRawValue)
        }
        let sortedGroups = groups.sorted { left, right in
            if left.key.day != right.key.day { return left.key.day > right.key.day }
            return left.key.mealType < right.key.mealType
        }
        var signatures = Set<[String]>()
        return sortedGroups.compactMap { _, group -> RecentMealEntry? in
            let items = group.sorted { $0.foodName < $1.foodName }.compactMap { MealEntryItem(record: $0) }
            guard !items.isEmpty, items.count == group.count else { return nil }
            let signature = items.map {
                "\($0.food.id)|\($0.food.name)|\($0.food.servingUnit)|\($0.food.baseAmount)|\($0.servingCount)|\($0.food.nutrition)"
            }
            guard signatures.insert(signature).inserted else { return nil }
            return RecentMealEntry(items: items)
        }.prefix(3).map { $0 }
    }
}

struct MealEntryChoice: Identifiable {
    let id: String
    let title: String
    let items: [MealEntryItem]
    var selection: MealFoodSelection? = nil
    var remainingFoods: [MealFoodInput] = []
    var continuationInput: MealFoodInput? = nil
    var portionInput: MealFoodInput? = nil
    var correctedText: String? = nil
    var requiresPackageCount = false
    var subtitle: String? = nil
    /// 수량 질문을 낸 음식의 앞선 모델 영양 추정(#41 2차 F). 답한 뒤 검색·영양 추정을 다시 하지 않고 쓴다.
    var estimate: MealNutritionEstimate? = nil
    /// "가까운 음식을 골라 주세요" 화면의 칸(#63 4b). 있으면 이 질문은 칸 화면으로 그린다.
    var closeFood: CloseFoodTile? = nil
}

/// 가까운 음식 고르기 화면의 한 칸(#63 4b). 칸에 보이는 숫자는 DB 값이나 DB에서 계산한 가운데 값이다.
struct CloseFoodTile {
    enum Kind: Equatable {
        /// 음식 DB 자료(추천·다음 후보)
        case food
        /// 종류 기준 추정(CategoryEstimates.json 분류 가운데 값)
        case categoryEstimate(categoryID: Int)
        /// 끝말 묶음 추정(MealSuffixEstimates.json, 예: 고기도시락 제품 가운데 값, #71). 검색 개선 기록은 종류 기준 추정과 같은 행동
        case suffixEstimate(suffix: String)

        var isSuffixEstimate: Bool { if case .suffixEstimate = self { true } else { false } }
        /// 직접 검색하기(검색 화면을 고르기 모드로 연다)
        case directSearch
    }

    let kind: Kind
    /// 대략 추정 칸(종류 기준 추정, 끝말 묶음 추정)
    var isEstimate: Bool {
        switch kind {
        case .categoryEstimate, .suffixEstimate: true
        case .food, .directSearch: false
        }
    }
    /// "추천" 또는 "AI 추천"
    var badge: String? = nil
    /// "약 482kcal" 또는 "양을 골라 계산"
    var calorieText: String? = nil
    /// "1그릇", "1인분 기준" 등
    var unitText: String? = nil
    /// 모델 분량 추정 없이 정해진 기록 항목. 고르면 이 항목을 그대로 기록한다(칸 kcal = 기록값).
    var preparedItem: MealEntryItem? = nil
    /// 고르면 수량 질문으로 간다(무게가 정해지지 않은 칸)
    var needsAmount = false
    /// 직접 검색의 입력(검색어로 미리 채우고, 고른 음식과 함께 분석을 이어 간다)
    var searchInput: MealFoodInput? = nil

    static let recommendedBadge = "추천"
    static let aiRecommendedBadge = "AI 추천"
    static let directSearchTitle = "직접 검색하기"
    static let pickAmountText = "양을 골라 계산"
    static let servingBasisText = "1인분 기준"
    static let questionTitle = "가까운 음식을 골라 주세요"

    /// 접근성 레이블: 이름·kcal·추천 여부
    func accessibilityLabel(title: String) -> String {
        if kind == .directSearch { return title }
        return [title, calorieText, unitText, badge].compactMap { $0 }.joined(separator: ", ")
    }
}

struct MealEntryQuestion {
    let id = UUID()
    let title: String
    let explanation: String
    let choices: [MealEntryChoice]
    var clarification: MealEntryChoice? = nil
    var inputPlaceholder = "재료나 조리 방법을 짧게 적어주세요"

    /// 가까운 음식 고르기 화면(#63 4b)인지
    var isCloseFoodQuestion: Bool { choices.contains { $0.closeFood != nil } }
}

enum MealEntryAnalysis {
    case question(MealEntryQuestion)
    case ready([MealEntryItem])
}

@MainActor
protocol MealEntryAnalyzing {
    func analyze(_ text: String) async throws -> MealEntryAnalysis
    func resolve(_ choice: MealEntryChoice) async throws -> MealEntryAnalysis
}

extension MealEntryAnalyzing {
    func resolve(_ choice: MealEntryChoice) async throws -> MealEntryAnalysis {
        .ready(choice.items)
    }
}

enum MealEntryError: LocalizedError {
    case unavailable(String)
    case invalidResult
    case inputTooLong
    case timedOut
    case foodNotFound(String)
    case portionUnknown(String)
    case generationFailed

    var errorDescription: String? {
        switch self {
        case .unavailable(let message):
            message
        case .invalidResult:
            "식사 정보를 확인하지 못했어요. 음식과 양을 다시 적어주세요."
        case .inputTooLong:
            "한 번에 음식 8개까지, 500자 이내로 적어주세요."
        case .timedOut:
            "분석이 오래 걸리고 있어요. 다시 시도하거나 음식을 나누어 입력해주세요."
        case .foodNotFound(let name):
            "‘\(name)’의 영양정보를 찾지 못했어요. 음식 이름을 구체적으로 적거나 직접 검색해주세요."
        case .portionUnknown(let name):
            "‘\(name)’의 분량을 아직 계산하지 못했어요. 반 인분, 한 그릇처럼 다른 표현으로 적거나 음식 종류를 더 알려주세요."
        case .generationFailed:
            "식사를 분석하지 못했어요. 음식과 먹은 양을 간단히 적고 다시 시도해주세요."
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
