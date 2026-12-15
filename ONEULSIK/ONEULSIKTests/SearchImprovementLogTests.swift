import Foundation
import SwiftData
import Testing
@testable import ONEULSIK

/// 검색 개선 기록(#51). 화면 경로(MealEntryViewModel: submit → 질문 선택)를 가짜 분석기로 돌려 a~e가 각각 남는지,
/// 기록이 식사 저장에 영향을 주지 않는지 본다. 기록은 테스트마다 임시 파일에 남긴다.
@MainActor
@Suite("검색 개선 기록", .serialized)
struct SearchImprovementLogTests {
    /// 정해 둔 분석 결과를 돌려주는 분석기. 질문 선택은 그 선택지의 항목으로 바로 기록한다(기본 resolve).
    private final class ScriptedAnalyzer: MealEntryAnalyzing {
        let result: () throws -> MealEntryAnalysis
        init(_ result: @escaping () throws -> MealEntryAnalysis) { self.result = result }
        func analyze(_ text: String) async throws -> MealEntryAnalysis { try result() }
    }

    private static func temporaryLog() -> SearchImprovementLog {
        SearchImprovementLog(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("search-log-\(UUID().uuidString).json"))
    }

    private static func food(_ id: String, _ name: String, kcalPer100: Double = 100) -> FoodCatalogItem {
        FoodCatalogItem(id: id, name: name, servingUnit: "인분", servingGrams: 100,
                        nutrition: NutritionValues(calories: kcalPer100, carbohydrateGrams: 10, proteinGrams: 5, fatGrams: 3))
    }

    private static func item(_ food: FoodCatalogItem, basis: MealNutritionBasis = .database) -> MealEntryItem {
        MealEntryItem(food: food, servingCount: 1, nutritionBasis: basis)
    }

    private static func choice(_ id: String, _ title: String, _ food: FoodCatalogItem, input: String) -> MealEntryChoice {
        let foodInput = MealFoodInput(name: input, sourceText: input, quantity: 1, unit: "인분", brand: "")
        return MealEntryChoice(id: id, title: title, items: [item(food)],
                               selection: MealFoodSelection(input: foodInput, food: food))
    }

    /// 가까운 음식 고르기(#63 4b) 칸. 음식·종류 칸은 고르면 칸의 항목을 기록한다(가짜 분석기는 선택지 items로 기록).
    private static func tile(_ id: String, _ food: FoodCatalogItem, input: String, kind: CloseFoodTile.Kind = .food,
                             badge: String? = nil, earlier: [MealEntryItem] = []) -> MealEntryChoice {
        let foodInput = MealFoodInput(name: input, sourceText: input, quantity: 1, unit: "인분", brand: "")
        var recorded = item(food)
        recorded = MealEntryItem(food: recorded.food, servingCount: 1, nutritionBasis: .similarFood)
        return MealEntryChoice(id: id, title: food.name, items: earlier + [recorded],
            selection: MealFoodSelection(input: foodInput, food: food, isSimilar: true),
            closeFood: CloseFoodTile(kind: kind, badge: badge, calorieText: AIMealEntryService.tileCalories(food.nutrition.calories),
                                     unitText: CloseFoodTile.servingBasisText, needsAmount: true))
    }

    private static func searchTile(input: String, earlier: [MealEntryItem] = []) -> MealEntryChoice {
        MealEntryChoice(id: "direct-search", title: CloseFoodTile.directSearchTitle, items: earlier,
            closeFood: CloseFoodTile(kind: .directSearch,
                                     searchInput: MealFoodInput(name: input, sourceText: input, quantity: 1, unit: "인분", brand: "")))
    }

    private static func closeFoodQuestion(_ choices: [MealEntryChoice]) -> MealEntryQuestion {
        MealEntryQuestion(title: CloseFoodTile.questionTitle, explanation: "", choices: choices)
    }

    private func run(_ text: String, analyzer: ScriptedAnalyzer, log: SearchImprovementLog,
                     select index: Int? = nil) async throws -> MealEntryViewModel {
        let model = MealEntryViewModel(mealType: .lunch, analyzer: analyzer, analysisTimeout: .seconds(30), searchLog: log)
        model.updateText(text)
        model.submit()
        try await wait { if case .analyzing = model.phase { return false } else { return true } }
        if let index, case .question(let question) = model.phase {
            model.select(question.choices[index])
            try await wait { if case .analyzing = model.phase { return false } else { return true } }
        }
        return model
    }

    private func wait(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        try await Task.sleep(for: .milliseconds(50))
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
    }

    /// 실제 분석 경로(DB 검색)는 전체 테스트 중 늦을 수 있어 넉넉히 기다린다.
    private func waitLong(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(60)
        try await Task.sleep(for: .milliseconds(50))
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
    }

    private func waitForEntries(_ log: SearchImprovementLog, count: Int) async throws {
        let clock = ContinuousClock()
        // 전체 테스트를 병렬로 돌리면 화면 분석 작업이 늦게 끝날 수 있어 넉넉히 기다린다.
        let deadline = clock.now + .seconds(15)
        while log.entries().count < count, clock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
    }

    private func check(_ id: String, _ input: String, _ entries: [SearchImprovementEntry],
                       reasons: [SearchImprovementEntry.Reason], action: SearchImprovementEntry.Action) {
        var failures: [Failure] = []
        if entries.count != 1 { failures.append(Failure(type: .error, message: "기록 \(entries.count)건(기대 1건)")) }
        if let entry = entries.first {
            if Set(entry.reasons) != Set(reasons) {
                failures.append(Failure(type: .error, message: "경우 \(entry.reasons.map(\.rawValue)) (기대 \(reasons.map(\.rawValue)))"))
            }
            if entry.action != action { failures.append(Failure(type: .error, message: "행동 \(entry.action.rawValue) (기대 \(action.rawValue))")) }
            if entry.inputText.isEmpty || entry.foodName.isEmpty { failures.append(Failure(type: .error, message: "입력 문장·음식 이름 없음")) }
        }
        report(suite: "검색 개선 기록", id: id, input: input,
               expected: "경우 \(reasons.map(\.rawValue).joined(separator: ",")), 행동 \(action.rawValue)",
               actual: entries.first?.summary ?? "기록 없음", failures: failures)
    }

    @Test("a 영양정보를 찾지 못함")
    func notFound() async throws {
        let log = Self.temporaryLog()
        _ = try await run("알수없는음식", analyzer: ScriptedAnalyzer { throw MealEntryError.foodNotFound("알수없는음식") }, log: log)
        check("SL01", "알수없는음식(영양정보 없음 오류)", log.entries(), reasons: [.notFound], action: .failed)
        log.clear()
    }

    @Test("b 가까운 음식 고르기 → 추천 칸 수락, 다른 음식 칸은 d")
    func similarQuestion() async throws {
        // 2026-12-10(#63 4b): "비슷한 음식 기준으로 기록할까요?"와 "목록에 없어요"가 가까운 음식 고르기 화면으로 바뀌었다.
        let suggested = Self.food("D405-297470000-0001", "선지해장국 내장")
        let other = Self.food("D105-256230000-0001", "해장국 선지", kcalPer100: 29)
        let question = Self.closeFoodQuestion([
            Self.tile("first", suggested, input: "선지해장국", badge: CloseFoodTile.recommendedBadge),
            Self.tile("second", other, input: "선지해장국"),
            Self.searchTile(input: "선지해장국")])
        let accepted = Self.temporaryLog()
        _ = try await run("선지해장국", analyzer: ScriptedAnalyzer { .question(question) }, log: accepted, select: 0)
        check("SL02", "가까운 음식 고르기에서 추천 칸 선택", accepted.entries(), reasons: [.similarQuestion], action: .accepted)
        accepted.clear()
        let changed = Self.temporaryLog()
        _ = try await run("선지해장국", analyzer: ScriptedAnalyzer { .question(question) }, log: changed, select: 1)
        check("SL03", "가까운 음식 고르기에서 다른 음식 칸 선택", changed.entries(), reasons: [.similarQuestion, .userChangedChoice], action: .otherItem)
        changed.clear()
    }

    @Test("c 이름 다름(질문 없이 기록)")
    func nameMismatch() async throws {
        let log = Self.temporaryLog()
        // 참고표에 없는 이름 '선지국'을 음식 DB의 '해장국 선지'(D105)로 기록한 경우(앱이 남기는 저장 출처 형식 그대로).
        // 2026-12-09(#61): 선지해장국은 참고표가 일부러 '해장국 선지'에 이은 이름이라 c가 아니어서(SL08) 입력을 바꿨다.
        var food = Self.food("D105-256230000-0001", "선지국", kcalPer100: 29)
        food.source = "식품의약품안전처 · 해장국 선지 영양값 기준"
        let item = Self.item(food)
        _ = try await run("선지국", analyzer: ScriptedAnalyzer { .ready([item]) }, log: log)
        try await waitForEntries(log, count: 1)
        check("SL04", "선지국 → DB 해장국 선지(질문 없이 기록)", log.entries(), reasons: [.nameMismatch], action: .automatic)
        log.clear()
    }

    @Test("d 다른 항목 직접 고름")
    func otherItem() async throws {
        let question = MealEntryQuestion(title: "어떤 제품을 드셨나요?", explanation: "",
                                         choices: [Self.choice("one", "첫 제품", Self.food("p1", "첫 제품"), input: "제품"),
                                                   Self.choice("two", "둘째 제품", Self.food("p2", "둘째 제품"), input: "제품")])
        let log = Self.temporaryLog()
        _ = try await run("제품", analyzer: ScriptedAnalyzer { .question(question) }, log: log, select: 1)
        check("SL05", "제품 질문에서 둘째 항목 선택", log.entries(), reasons: [.userChangedChoice], action: .otherItem)
        log.clear()
    }

    @Test("e 열량 확인 문구, 기록이 식사 저장에 영향 없음")
    func calorieCheckAndSaving() async throws {
        let food = Self.food("big", "큰 음식", kcalPer100: 1200)
        let question = MealEntryQuestion(title: "열량이 높게 계산됐어요", explanation: "",
                                         choices: [Self.choice("keep", "맞아요, 그대로 기록", food, input: "큰 음식")])
        let log = Self.temporaryLog()
        let model = try await run("큰 음식", analyzer: ScriptedAnalyzer { .question(question) }, log: log, select: 0)
        check("SL06", "열량 확인 질문에서 그대로 기록", log.entries(), reasons: [.calorieCheck], action: .accepted)

        // 같은 결과를 기록 있음·없음(지운 뒤)으로 저장해 저장된 식사가 같은지 본다.
        let container = try ModelContainer(for: UserProfile.self, MealRecord.self, WeightRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = MealRecordStore(modelContext: container.mainContext)
        let savedWithLog = model.save(store: store, userID: 1, date: .now)
        let withLog = try container.mainContext.fetch(FetchDescriptor<MealRecord>()).map { "\($0.foodName) \($0.calories)" }
        log.clear()
        let second = try await run("큰 음식", analyzer: ScriptedAnalyzer { .question(question) }, log: log, select: 0)
        log.clear()
        let otherContainer = try ModelContainer(for: UserProfile.self, MealRecord.self, WeightRecord.self,
                                                configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let savedAfterClear = second.save(store: MealRecordStore(modelContext: otherContainer.mainContext), userID: 1, date: .now)
        let afterClear = try otherContainer.mainContext.fetch(FetchDescriptor<MealRecord>()).map { "\($0.foodName) \($0.calories)" }
        var failures: [Failure] = []
        if !savedWithLog || !savedAfterClear { failures.append(Failure(type: .error, message: "저장 실패(기록 있음 \(savedWithLog), 지운 뒤 \(savedAfterClear))")) }
        if withLog != afterClear || withLog.isEmpty { failures.append(Failure(type: .error, message: "저장된 식사 다름: \(withLog) / \(afterClear)")) }
        if !log.entries().isEmpty { failures.append(Failure(type: .error, message: "지운 뒤에도 기록 \(log.entries().count)건")) }
        report(suite: "검색 개선 기록", id: "SL07", input: "같은 입력을 기록 있음·지운 뒤로 저장",
               expected: "둘 다 저장되고 저장된 식사가 같음, 기록 지우기는 식사 기록과 따로",
               actual: "기록 있음 \(withLog), 지운 뒤 \(afterClear)", failures: failures)
    }

    // MARK: - #61 검색 개선 기록 정리

    private func checkNoEntry(_ id: String, _ input: String, _ log: SearchImprovementLog) async throws {
        try await Task.sleep(for: .milliseconds(300))
        let entries = log.entries()
        report(suite: "검색 개선 기록", id: id, input: input, expected: "기록 없음",
               actual: entries.first?.summary ?? "기록 없음",
               failures: entries.isEmpty ? [] : [Failure(type: .error, message: "기록 \(entries.count)건(기대 0건)")])
    }

    @Test("참고표·같은 이름 제품처럼 일부러 이은 자료는 c가 아님")
    func intentionalLinks() async throws {
        // 참고표: 선지해장국 → 해장국 선지
        var reference = Self.food("D105-256230000-0001", "선지해장국", kcalPer100: 29)
        reference.source = "식품의약품안전처 · 해장국 선지 영양값 기준"
        let referenceItem = Self.item(reference)
        let log = Self.temporaryLog()
        _ = try await run("선지해장국", analyzer: ScriptedAnalyzer { .ready([referenceItem]) }, log: log)
        try await checkNoEntry("SL08", "선지해장국 → 참고표가 이은 해장국 선지", log)
        log.clear()
        // 같은 이름 제품의 가운데 제품: 출처에 업체명만 붙은 같은 이름
        var product = Self.food("P-ICETEA", "아이스티", kcalPer100: 40)
        product.source = "식품의약품안전처 · 어느식품 아이스티 영양값 기준"
        var productItem = Self.item(product)
        productItem.productNote = ProductBasisText.product(brand: "어느식품", name: "아이스티", recordedName: "아이스티")
        let productLog = Self.temporaryLog()
        _ = try await run("아이스티", analyzer: ScriptedAnalyzer { .ready([productItem]) }, log: productLog)
        try await checkNoEntry("SL09", "아이스티 → 같은 이름 제품 가운데 값", productLog)
        productLog.clear()
    }

    @Test("종류 질문에서 둘째 선택지는 d가 아님")
    func kindQuestion() async throws {
        let question = MealEntryQuestion(title: "어떤 돼지갈비를 드셨나요?", explanation: "",
                                         choices: [Self.choice("grill", "돼지갈비구이", Self.food("g", "돼지갈비구이"), input: "돼지갈비구이"),
                                                   Self.choice("stew", "돼지갈비찜", Self.food("s", "돼지갈비찜"), input: "돼지갈비찜")])
        let log = Self.temporaryLog()
        _ = try await run("돼지갈비", analyzer: ScriptedAnalyzer { .question(question) }, log: log, select: 1)
        try await checkNoEntry("SL10", "돼지갈비 종류 질문에서 돼지갈비찜 선택", log)
        log.clear()
    }

    @Test("여러 음식 문장의 제안은 질문한 음식 이름·kcal, kcal 기준 표시")
    func multiFoodDescribe() async throws {
        // 같은 문장에서 앞서 기록한 김밥(300kcal)이 선택지 items에 들어 있어도 제안은 질문한 선지해장국 내장이어야 한다.
        let earlier = Self.item(Self.food("D-KIMBAP", "김밥", kcalPer100: 300))
        let suggested = Self.food("D405-297470000-0001", "선지해장국 내장", kcalPer100: 62)
        let input = MealFoodInput(name: "선지해장국", sourceText: "선지해장국", quantity: 1, unit: "인분", brand: "")
        _ = input
        let question = Self.closeFoodQuestion([
            Self.tile("first", suggested, input: "선지해장국", badge: CloseFoodTile.recommendedBadge, earlier: [earlier]),
            Self.tile("second", Self.food("D105-256230000-0001", "해장국 선지", kcalPer100: 29), input: "선지해장국", earlier: [earlier])
        ])
        let log = Self.temporaryLog()
        _ = try await run("김밥 한 줄이랑 선지해장국", analyzer: ScriptedAnalyzer { .question(question) }, log: log, select: 1)
        let entry = log.entries().first
        var failures: [Failure] = []
        if entry?.foodName != "선지해장국" { failures.append(Failure(type: .error, message: "음식 \(entry?.foodName ?? "-")")) }
        if entry?.suggestedName != "선지해장국 내장" || entry?.suggestedKcal != 62 || entry?.suggestedKcalBasis != "100g당" {
            failures.append(Failure(type: .error, message: "제안 \(entry?.suggestedName ?? "-") \(entry?.suggestedKcal ?? -1) \(entry?.suggestedKcalBasis ?? "-")"))
        }
        if entry?.selectedName?.contains("김밥") == true || entry?.selectedName != "해장국 선지" || entry?.selectedKcal != 29 {
            failures.append(Failure(type: .error, message: "선택 \(entry?.selectedName ?? "-") \(entry?.selectedKcal ?? -1)"))
        }
        if entry?.summary.contains("제안 선지해장국 내장 62kcal(100g당)") != true {
            failures.append(Failure(type: .error, message: "문구에 kcal 기준 없음"))
        }
        report(suite: "검색 개선 기록", id: "SL11", input: "김밥 한 줄이랑 선지해장국(가까운 음식 고르기에서 다른 음식 칸)",
               expected: "제안 선지해장국 내장 62kcal(100g당), 선택 해장국 선지 29kcal, 경우 b,d",
               actual: entry?.summary ?? "기록 없음", failures: failures)
        log.clear()
    }

    @Test("대체 항목: 옻닭해장국 가까운 음식 고르기에서 직접 검색(삼계탕) → b, d, 직접 검색")
    func substituteRejected() async throws {
        // 실제 분석 경로(AIMealEntryService + 가짜 해석기, M253과 같은 응답). 전체 테스트 중에는 DB 검색이 늦어 분석 제한 시간을 넉넉히 둔다.
        // 2026-12-10(#63 4b): "목록에 없어요"(AI 영양 추정)가 없어졌다. 2차: 추천이 있는 화면에는 종류 기준 추정 칸이 없어
        // [닭백숙, 직접 검색]이고, 닭백숙 대신 직접 검색에서 삼계탕을 고른다.
        let json = #"{"food":"옻닭해장국","portion":{"amount":1,"unit":"인분"}}"#
        let script = try JSONDecoder().decode(MealCase.LLM.self, from: Data(json.utf8))
        let service = AIMealEntryService(interpreter: FakeMealFoodInterpreter(script: script), catalog: FoodCatalogService())
        let log = Self.temporaryLog()
        let model = MealEntryViewModel(mealType: .lunch, analyzer: service, analysisTimeout: .seconds(120), searchLog: log)
        model.updateText("옻닭해장국")
        model.submit()
        try await waitLong { if case .analyzing = model.phase { return false } else { return true } }
        var failures: [Failure] = []
        var shown = "질문 없음(\(model.phase))"
        var picked = ""
        if case .question(let question) = model.phase {
            shown = "\(question.title) → \(question.choices.map(\.title).joined(separator: ", "))"
            if !question.isCloseFoodQuestion || question.choices.first?.title != "닭백숙"
                || question.choices.first?.closeFood?.badge != CloseFoodTile.recommendedBadge {
                failures.append(Failure(type: .question, message: "대체 칸 화면 아님: \(shown)"))
            }
            if question.choices.map(\.title) != ["닭백숙", CloseFoodTile.directSearchTitle] {
                failures.append(Failure(type: .question, message: "칸 \(question.choices.map(\.title))"))
            }
            if let search = question.choices.first(where: { $0.closeFood?.kind == .directSearch }) {
                model.select(search)
                if let request = model.directSearchRequest,
                   let food = try await FoodCatalogService().food(id: "D405-228000000-0001") {   // 삼계탕
                    picked = food.recordedName
                    model.finishDirectSearch(request, picked: food)
                    try await waitLong { if case .analyzing = model.phase { return false } else { return true } }
                } else {
                    failures.append(Failure(type: .question, message: "직접 검색 요청 또는 삼계탕 자료 없음"))
                }
            } else {
                failures.append(Failure(type: .question, message: "직접 검색 칸 없음"))
            }
        } else {
            failures.append(Failure(type: .question, message: "질문 없이 기록됨(자동 기록)"))
        }
        try await waitForEntries(log, count: 1)
        let entry = log.entries().first
        if let entry {
            if Set(entry.reasons) != [.similarQuestion, .userChangedChoice] {
                failures.append(Failure(type: .error, message: "경우 \(entry.reasons.map(\.rawValue)) (기대 b,d)"))
            }
            if entry.action != .directSearch { failures.append(Failure(type: .error, message: "행동 \(entry.action.rawValue) (기대 직접 검색)")) }
            if entry.suggestedName?.contains("닭백숙") != true { failures.append(Failure(type: .error, message: "제안 \(entry.suggestedName ?? "-")")) }
            if entry.selectedName != picked { failures.append(Failure(type: .error, message: "선택 \(entry.selectedName ?? "-")")) }
        } else {
            failures.append(Failure(type: .error, message: "기록 없음"))
        }
        if model.items.contains(where: { $0.food.source.contains("닭백숙 영양값 기준") }) {
            failures.append(Failure(type: .error, message: "삼계탕을 골랐는데 닭백숙 값으로 기록됨"))
        }
        report(suite: "검색 개선 기록", id: "SL12", input: "옻닭해장국(대체 칸 화면에서 직접 검색 → 삼계탕)",
               expected: "가까운 음식 고르기(닭백숙 추천, 직접 검색) → 직접 검색, 경우 b,d, 행동 직접 검색, 선택 삼계탕",
               actual: "\(shown) / \(entry?.summary ?? "기록 없음") / 기록 \(model.items.map { "\($0.food.name) \($0.displayedCalories)kcal" })",
               failures: failures)
        log.clear()
    }

    // 2026-12-15(#83): 종류 기준 추정을 고르면 경우 a 대신 f(SL13 기대값 a → f).
    @Test("추천 없는 화면(DB 후보 없음)에서 종류 기준 추정 → f, 종류 기준 추정")
    func categoryWithoutRecommendation() async throws {
        let category = Self.food("CATEGORY-1-g", "밥류 자료 가운데 값", kcalPer100: 159)
        let question = Self.closeFoodQuestion([
            Self.tile("category-1", category, input: "규동", kind: .categoryEstimate(categoryID: 1)),
            Self.searchTile(input: "규동")])
        let log = Self.temporaryLog()
        _ = try await run("규동", analyzer: ScriptedAnalyzer { .question(question) }, log: log, select: 0)
        check("SL13", "추천 없는 가까운 음식 고르기에서 종류 기준 추정", log.entries(), reasons: [.categoryEstimate], action: .categoryEstimate)
        log.clear()
    }

    @Test("직접 검색: 고르면 직접 검색·d와 고른 음식, 고르지 않으면 응답 없음")
    func directSearch() async throws {
        let suggested = Self.food("D101-0001", "불고기덮밥", kcalPer100: 150)
        let question = Self.closeFoodQuestion([
            Self.tile("first", suggested, input: "규동", badge: CloseFoodTile.aiRecommendedBadge),
            Self.searchTile(input: "규동")])
        // 고른 음식으로 분석을 이어 간다(가짜 분석기: 고른 음식 1인분으로 기록)
        final class PickAnalyzer: MealEntryAnalyzing {
            let question: MealEntryQuestion
            init(_ question: MealEntryQuestion) { self.question = question }
            func analyze(_ text: String) async throws -> MealEntryAnalysis { .question(question) }
            func resolve(_ choice: MealEntryChoice) async throws -> MealEntryAnalysis {
                guard let selection = choice.selection else { throw MealEntryError.invalidResult }
                return .ready(choice.items + [MealEntryItem(food: selection.food, servingCount: 1)])
            }
        }
        let picked = Self.food("D101-0002", "소고기덮밥", kcalPer100: 160)
        let log = Self.temporaryLog()
        let model = MealEntryViewModel(mealType: .lunch, analyzer: PickAnalyzer(question), analysisTimeout: .seconds(30), searchLog: log)
        model.updateText("규동")
        model.submit()
        try await wait { if case .analyzing = model.phase { return false } else { return true } }
        var failures: [Failure] = []
        guard case .question(let shown) = model.phase, let search = shown.choices.last else {
            report(suite: "검색 개선 기록", id: "SL14", input: "규동", expected: "질문", actual: "\(model.phase)",
                   failures: [Failure(type: .question, message: "질문 아님")])
            return
        }
        model.select(search)
        guard let request = model.directSearchRequest else {
            report(suite: "검색 개선 기록", id: "SL14", input: "규동", expected: "검색 열기 요청", actual: "요청 없음",
                   failures: [Failure(type: .question, message: "직접 검색 요청 없음")])
            return
        }
        if request.query != "규동" { failures.append(Failure(type: .error, message: "검색어 \(request.query)")) }
        model.finishDirectSearch(request, picked: picked)
        try await wait { if case .analyzing = model.phase { return false } else { return true } }
        try await waitForEntries(log, count: 1)
        let entry = log.entries().first
        if entry?.action != .directSearch || Set(entry?.reasons ?? []) != [.similarQuestion, .userChangedChoice] {
            failures.append(Failure(type: .error, message: "기록 \(entry?.summary ?? "없음")"))
        }
        if entry?.selectedName != "소고기덮밥" || entry?.selectedKcal != 160 {
            failures.append(Failure(type: .error, message: "고른 음식 \(entry?.selectedName ?? "-") \(entry?.selectedKcal ?? -1)"))
        }
        if model.items.map(\.food.name) != ["소고기덮밥"] { failures.append(Failure(type: .error, message: "기록 \(model.items.map(\.food.name))")) }
        report(suite: "검색 개선 기록", id: "SL14", input: "규동(가까운 음식 고르기 → 직접 검색에서 소고기덮밥)",
               expected: "경우 b,d, 행동 직접 검색, 선택 소고기덮밥 160kcal", actual: entry?.summary ?? "기록 없음", failures: failures)
        log.clear()

        // 고르지 않고 돌아오면 선택 화면이 그대로고, 화면을 떠나면 응답 없음으로 남는다.
        let noPickLog = Self.temporaryLog()
        let second = MealEntryViewModel(mealType: .lunch, analyzer: PickAnalyzer(question), analysisTimeout: .seconds(30), searchLog: noPickLog)
        second.updateText("규동")
        second.submit()
        try await wait { if case .analyzing = second.phase { return false } else { return true } }
        var noPickFailures: [Failure] = []
        if case .question(let again) = second.phase, let searchAgain = again.choices.last {
            second.select(searchAgain)
            if let request = second.directSearchRequest { second.finishDirectSearch(request, picked: nil) }
            if case .question = second.phase {} else { noPickFailures.append(Failure(type: .question, message: "선택 화면으로 돌아오지 않음: \(second.phase)")) }
            if second.directSearchRequest != nil { noPickFailures.append(Failure(type: .error, message: "검색 요청이 남음")) }
        }
        second.flushPendingSearchLog()
        let noPick = noPickLog.entries().first
        if noPickLog.entries().count != 1 || noPick?.action != .noResponse {
            noPickFailures.append(Failure(type: .error, message: "기록 \(noPickLog.entries().map(\.summary))"))
        }
        report(suite: "검색 개선 기록", id: "SL15", input: "규동(직접 검색에서 고르지 않고 돌아옴)",
               expected: "선택 화면 유지, 떠나면 경우 b, 행동 응답 없음", actual: noPick?.summary ?? "기록 없음", failures: noPickFailures)
        noPickLog.clear()
    }

    @Test("추천 없는 화면에서 끝말 묶음 추정 → g, 추천 있는 화면에서 종류 기준 추정 → b,d,f (#83)")
    func estimateReasons() async throws {
        let suffix = Self.food("SUFFIX-도시락-g", "도시락 제품 가운데 값", kcalPer100: 160)
        let suffixQuestion = Self.closeFoodQuestion([
            Self.tile("suffix-도시락", suffix, input: "고기도시락", kind: .suffixEstimate(suffix: "도시락")),
            Self.searchTile(input: "고기도시락")])
        let suffixLog = Self.temporaryLog()
        _ = try await run("고기도시락", analyzer: ScriptedAnalyzer { .question(suffixQuestion) }, log: suffixLog, select: 0)
        check("SL16", "추천 없는 가까운 음식 고르기에서 끝말 묶음 추정", suffixLog.entries(), reasons: [.suffixEstimate], action: .categoryEstimate)
        suffixLog.clear()

        let suggested = Self.food("D405-297470000-0001", "선지해장국 내장")
        let category = Self.food("CATEGORY-9-g", "국·탕류 자료 가운데 값", kcalPer100: 60)
        let question = Self.closeFoodQuestion([
            Self.tile("first", suggested, input: "선지해장국", badge: CloseFoodTile.recommendedBadge),
            Self.tile("category-9", category, input: "선지해장국", kind: .categoryEstimate(categoryID: 9)),
            Self.searchTile(input: "선지해장국")])
        let log = Self.temporaryLog()
        _ = try await run("선지해장국", analyzer: ScriptedAnalyzer { .question(question) }, log: log, select: 1)
        check("SL17", "추천 있는 가까운 음식 고르기에서 종류 기준 추정", log.entries(),
              reasons: [.similarQuestion, .userChangedChoice, .categoryEstimate], action: .categoryEstimate)
        log.clear()
    }

    @Test("#83 전에 저장된 기록(경우 a·종류 기준 추정, 기준 없는 kcal)을 그대로 읽는다")
    func readsOldEntries() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("search-log-old-\(UUID().uuidString).json")
        let old = #"[{"id":"7F1C2C4E-1D2B-4C51-9A8E-3B1F0D6A2E11","date":"2026-12-10T03:21:00Z","inputText":"규동","foodName":"규동","reasons":["a"],"selectedName":"밥류 자료 가운데 값","selectedKcal":159,"action":"종류 기준 추정"},{"id":"0B5F4C1A-8E2D-4F7B-B1A3-6C9D2E4F8A07","date":"2026-12-10T03:22:00Z","inputText":"선지해장국","foodName":"선지해장국","reasons":["b","d"],"suggestedName":"선지해장국 내장","suggestedKcal":79,"action":"다른 항목"}]"#
        try Data(old.utf8).write(to: url)
        let log = SearchImprovementLog(fileURL: url)
        let entries = log.entries()
        var failures: [Failure] = []
        if entries.map(\.reasons) != [[.notFound], [.similarQuestion, .userChangedChoice]] || entries.map(\.action) != [.categoryEstimate, .otherItem] {
            failures.append(Failure(type: .error, message: "읽은 기록 \(entries.map(\.summary))"))
        }
        // 새 기록을 덧붙여도 옛 기록이 남는다.
        log.append(SearchImprovementEntry(date: .now, inputText: "고기도시락", foodName: "고기도시락", reasons: [.suffixEstimate], action: .categoryEstimate))
        if log.entries().count != 3 || log.entries().first?.reasons != [.notFound] {
            failures.append(Failure(type: .error, message: "덧붙인 뒤 \(log.entries().map(\.summary))"))
        }
        report(suite: "검색 개선 기록", id: "SL18", input: "#83 전 기록 파일 2건 + 새 기록 1건",
               expected: "옛 기록 2건 그대로(경우 a / b,d), 덧붙인 뒤 3건", actual: log.entries().map(\.summary).joined(separator: " / "), failures: failures)
        log.clear()
    }
}
