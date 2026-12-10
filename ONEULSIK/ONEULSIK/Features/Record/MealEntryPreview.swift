#if DEBUG
import SwiftUI

private struct PreviewMealEntryAnalyzer: MealEntryAnalyzing {
    func analyze(_ text: String) async throws -> MealEntryAnalysis {
        try await Task.sleep(for: .milliseconds(700))
        if text.contains("스파게티") || text.contains("파스타") {
            if text.contains("크림") { return .ready([MealEntryPreviewData.pasta("크림")]) }
            if text.contains("토마토") { return .ready([MealEntryPreviewData.pasta("토마토")]) }
            if text.contains("오일") { return .ready([MealEntryPreviewData.pasta("오일")]) }
            return .question(MealEntryPreviewData.sauceQuestion)
        }
        if text.contains("김밥") {
            return .ready(text.contains("라면") ? MealEntryPreviewData.gimbapAndRamen : [MealEntryPreviewData.gimbapAndRamen[0]])
        }
        throw MealEntryError.invalidResult
    }
}

private enum MealEntryPreviewData {
    static func item(_ name: String, unit: String, grams: Double, calories: Double) -> MealEntryItem {
        MealEntryItem(
            food: FoodCatalogItem(
                id: "preview-\(name)", name: name, servingUnit: unit, servingGrams: grams,
                nutrition: NutritionValues(calories: calories, carbohydrateGrams: 70, proteinGrams: 15, fatGrams: 12)
            ),
            servingCount: 1
        )
    }

    static let gimbapAndRamen = [
        item("김밥", unit: "줄", grams: 200, calories: 320),
        item("라면", unit: "그릇", grams: 500, calories: 500)
    ]

    static func pasta(_ sauce: String) -> MealEntryItem {
        item("\(sauce) 스파게티", unit: "인분", grams: 400, calories: 600)
    }

    static var sauceQuestion: MealEntryQuestion {
        MealEntryQuestion(
            title: "어떤 소스였나요?",
            explanation: "가까운 종류 하나만 골라주세요",
            choices: ["토마토", "크림", "오일"].map {
                MealEntryChoice(id: $0, title: $0, items: [pasta($0)])
            }
        )
    }

    /// 가까운 음식 고르기(#63 4b) 예시. 음식 이름은 이 파일의 기존 예시만 쓰고, 종류 기준 추정은 CategoryEstimates.json에서 읽는다.
    static var closeFoodQuestion: MealEntryQuestion {
        let gimbap = gimbapAndRamen[0], ramen = gimbapAndRamen[1]
        func tile(_ item: MealEntryItem, badge: String?) -> MealEntryChoice {
            MealEntryChoice(id: item.food.id, title: item.food.name, items: [], closeFood: CloseFoodTile(kind: .food, badge: badge,
                calorieText: AIMealEntryService.tileCalories(item.nutrition.calories), unitText: item.amountDescription, preparedItem: item))
        }
        var choices = [tile(gimbap, badge: CloseFoodTile.aiRecommendedBadge), tile(ramen, badge: nil)]
        if let category = CategoryEstimateCatalog.entries.first {
            choices.append(MealEntryChoice(id: "category", title: category.title, items: [],
                closeFood: CloseFoodTile(kind: .categoryEstimate(categoryID: category.id), calorieText: CloseFoodTile.pickAmountText, needsAmount: true)))
        }
        choices.append(MealEntryChoice(id: "search", title: CloseFoodTile.directSearchTitle, items: [],
            closeFood: CloseFoodTile(kind: .directSearch)))
        return MealEntryQuestion(title: CloseFoodTile.questionTitle,
            explanation: "‘\(gimbap.food.name)’\(AIMealEntryService.topicParticle(gimbap.food.name)) 음식 DB에 정확한 자료가 없어요. 고른 음식 기준으로 계산해요",
            choices: choices)
    }

    static var recents: [RecentMealEntry] {
        [
            RecentMealEntry(items: gimbapAndRamen),
            RecentMealEntry(items: [item("짜장면", unit: "그릇", grams: 650, calories: 800)]),
            RecentMealEntry(items: [item("쌀밥 · 된장찌개", unit: "인분", grams: 600, calories: 520)])
        ]
    }

    static func model(text: String = "", phase: MealEntryViewModel.Phase = .idle, empty: Bool = false) -> MealEntryViewModel {
        let model = MealEntryViewModel(mealType: .lunch, analyzer: PreviewMealEntryAnalyzer())
        model.configurePreview(text: text, phase: phase, recentMeals: empty ? [] : recents, items: gimbapAndRamen)
        return model
    }
}

#Preview("식사 입력 · 기본") {
    MealEntryView(previewModel: MealEntryPreviewData.model())
}

#Preview("식사 입력 · 활성") {
    MealEntryView(previewModel: MealEntryPreviewData.model(text: "밥"))
}

#Preview("식사 입력 · 여러 줄") {
    MealEntryView(previewModel: MealEntryPreviewData.model(text: "김밥 반 줄\n라면 한 개\n계란빵 한 개\n"))
}

#Preview("식사 입력 · 분석 중") {
    MealEntryView(previewModel: MealEntryPreviewData.model(text: "김밥 한 줄이랑 라면", phase: .analyzing))
}

#Preview("식사 입력 · 추가 선택") {
    MealEntryView(previewModel: MealEntryPreviewData.model(text: "스파게티", phase: .question(MealEntryPreviewData.sauceQuestion)))
}

#Preview("식사 입력 · 가까운 음식 고르기") {
    MealEntryView(previewModel: MealEntryPreviewData.model(text: "김밥", phase: .question(MealEntryPreviewData.closeFoodQuestion)))
}

#Preview("식사 입력 · 확인") {
    MealEntryView(previewModel: MealEntryPreviewData.model(text: "김밥 한 줄이랑 라면", phase: .ready))
}

#Preview("식사 입력 · 첫 기록") {
    MealEntryView(previewModel: MealEntryPreviewData.model(empty: true))
}

#Preview("식사 입력 · 분석 불가") {
    MealEntryView(previewModel: MealEntryPreviewData.model(text: "김밥", phase: .failed("Apple Intelligence를 사용할 수 없어요. 기기 설정을 확인해주세요.")))
}

#Preview("식사 입력 · 분량 오류") {
    MealEntryView(previewModel: MealEntryPreviewData.model(
        text: "돼지갈비 한국자\n흑미밥 한공기\n김치 조금\n생선까스 두개\n부추김치",
        phase: .failed(MealEntryError.portionUnknown("돼지갈비").localizedDescription)))
}
#endif
