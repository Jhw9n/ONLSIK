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

    private static func choice(_ id: String, _ title: String, _ food: FoodCatalogItem, input: String, estimate: Bool = false) -> MealEntryChoice {
        let foodInput = MealFoodInput(name: input, sourceText: input, quantity: 1, unit: "인분", brand: "")
        var choice = MealEntryChoice(id: id, title: title, items: [item(food)],
                                     selection: MealFoodSelection(input: foodInput, food: food))
        if estimate { choice.estimateInput = foodInput }
        return choice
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

    @Test("b 비슷한 음식 질문 → 수락, d 거절")
    func similarQuestion() async throws {
        let suggested = Self.food("D405-297470000-0001", "선지해장국 내장")
        let question = MealEntryQuestion(title: "비슷한 음식 기준으로 기록할까요?", explanation: "",
                                         choices: [Self.choice("first", "선지해장국 내장", suggested, input: "선지해장국"),
                                                   Self.choice("none", "목록에 없어요", Self.food("estimate", "선지해장국"), input: "선지해장국", estimate: true)])
        let accepted = Self.temporaryLog()
        _ = try await run("선지해장국", analyzer: ScriptedAnalyzer { .question(question) }, log: accepted, select: 0)
        check("SL02", "비슷한 음식 질문에서 첫 제안 선택", accepted.entries(), reasons: [.similarQuestion], action: .accepted)
        accepted.clear()
        let rejected = Self.temporaryLog()
        _ = try await run("선지해장국", analyzer: ScriptedAnalyzer { .question(question) }, log: rejected, select: 1)
        check("SL03", "비슷한 음식 질문에서 ‘목록에 없어요’ 선택", rejected.entries(), reasons: [.similarQuestion, .userChangedChoice], action: .rejected)
        rejected.clear()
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
        let question = MealEntryQuestion(title: "비슷한 음식 기준으로 기록할까요?", explanation: "", choices: [
            MealEntryChoice(id: "first", title: "선지해장국 내장", items: [earlier],
                            selection: MealFoodSelection(input: input, food: suggested, isSimilar: true)),
            { var c = MealEntryChoice(id: "none", title: "목록에 없어요", items: [earlier]); c.estimateInput = input; return c }()
        ])
        let log = Self.temporaryLog()
        _ = try await run("김밥 한 줄이랑 선지해장국", analyzer: ScriptedAnalyzer { .question(question) }, log: log, select: 1)
        let entry = log.entries().first
        var failures: [Failure] = []
        if entry?.foodName != "선지해장국" { failures.append(Failure(type: .error, message: "음식 \(entry?.foodName ?? "-")")) }
        if entry?.suggestedName != "선지해장국 내장" || entry?.suggestedKcal != 62 || entry?.suggestedKcalBasis != "100g당" {
            failures.append(Failure(type: .error, message: "제안 \(entry?.suggestedName ?? "-") \(entry?.suggestedKcal ?? -1) \(entry?.suggestedKcalBasis ?? "-")"))
        }
        if entry?.selectedName?.contains("김밥") == true || entry?.selectedKcal != nil {
            failures.append(Failure(type: .error, message: "선택 \(entry?.selectedName ?? "-") \(entry?.selectedKcal ?? -1)"))
        }
        if entry?.summary.contains("제안 선지해장국 내장 62kcal(100g당)") != true {
            failures.append(Failure(type: .error, message: "문구에 kcal 기준 없음"))
        }
        report(suite: "검색 개선 기록", id: "SL11", input: "김밥 한 줄이랑 선지해장국(비슷한 음식 질문에서 목록에 없어요)",
               expected: "제안 선지해장국 내장 62kcal(100g당), 선택 AI 영양 추정, 경우 b,d",
               actual: entry?.summary ?? "기록 없음", failures: failures)
        log.clear()
    }

    @Test("대체 항목 거절: 옻닭해장국 비슷한 음식 질문에서 목록에 없어요 → b, d")
    func substituteRejected() async throws {
        // 실제 분석 경로(AIMealEntryService + 가짜 해석기, M253과 같은 응답). 전체 테스트 중에는 DB 검색이 늦어 분석 제한 시간을 넉넉히 둔다.
        let json = #"{"food":"옻닭해장국","portion":{"amount":1,"unit":"인분"},"estimate":{"referenceFood":"삼계탕","amount":700,"amountUnit":"g","calories":80,"carbohydrate":3,"protein":9,"fat":3.5,"ingredients":"닭, 옻나무, 마늘, 대추"}}"#
        let script = try JSONDecoder().decode(MealCase.LLM.self, from: Data(json.utf8))
        let service = AIMealEntryService(interpreter: FakeMealFoodInterpreter(script: script), catalog: FoodCatalogService())
        let log = Self.temporaryLog()
        let model = MealEntryViewModel(mealType: .lunch, analyzer: service, analysisTimeout: .seconds(120), searchLog: log)
        model.updateText("옻닭해장국")
        model.submit()
        try await waitLong { if case .analyzing = model.phase { return false } else { return true } }
        var failures: [Failure] = []
        var shown = "질문 없음(\(model.phase))"
        if case .question(let question) = model.phase {
            shown = "\(question.title) → \(question.choices.map(\.title).joined(separator: ", "))"
            if !question.title.contains("비슷한 음식") || question.choices.first?.title != "닭백숙" {
                failures.append(Failure(type: .question, message: "대체 질문 아님: \(shown)"))
            }
            if let reject = question.choices.first(where: { $0.title == AIMealEntryService.estimateChoiceTitle }) {
                model.select(reject)
                try await waitLong { if case .analyzing = model.phase { return false } else { return true } }
            } else {
                failures.append(Failure(type: .question, message: "목록에 없어요 선택지 없음"))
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
            if entry.action != .rejected { failures.append(Failure(type: .error, message: "행동 \(entry.action.rawValue) (기대 거절)")) }
            if entry.suggestedName?.contains("닭백숙") != true { failures.append(Failure(type: .error, message: "제안 \(entry.suggestedName ?? "-")")) }
        } else {
            failures.append(Failure(type: .error, message: "기록 없음"))
        }
        if model.items.contains(where: { $0.food.source.contains("닭백숙 영양값 기준") }) {
            failures.append(Failure(type: .error, message: "거절했는데 닭백숙 값으로 기록됨"))
        }
        report(suite: "검색 개선 기록", id: "SL12", input: "옻닭해장국(대체 질문에서 목록에 없어요)",
               expected: "비슷한 음식 질문(닭백숙 첫 선택지) → 거절 흐름, 경우 b,d, 행동 거절",
               actual: "\(shown) / \(entry?.summary ?? "기록 없음") / 기록 \(model.items.map { "\($0.food.name) \($0.displayedCalories)kcal" })",
               failures: failures)
        log.clear()
    }
}
