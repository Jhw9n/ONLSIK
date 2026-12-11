#if DEBUG
import Foundation

/// 검색 정확도 평가 세트(#53, Resource/Evaluation/EvaluationSet.json)를 AI 식사 입력 흐름으로 끝까지 돌려 항목별 결과와 판정을 만든다.
/// 앱의 검색·분량·영양 결정은 바꾸지 않고 AIMealEntryService의 결과만 읽는다. 식사 기록(MealRecord)과 검색 개선 기록은 남기지 않는다.
/// 시뮬레이터 테스트(MealEvaluationTests, 가짜 해석기)와 Debug 빌드 설정 화면의 "평가 세트 실행"(실기기 AI)이 같은 실행기를 쓴다.
/// 판정은 기준선 측정용이라 기대와 달라도 테스트 실패로 치지 않는다.
nonisolated struct MealEvaluationSet: Decodable, Sendable {
    let cases: [MealEvaluationCase]

    static func load(bundle: Bundle = .main) throws -> MealEvaluationSet {
        guard let url = bundle.url(forResource: "EvaluationSet", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(MealEvaluationSet.self, from: Data(contentsOf: url))
    }
}

nonisolated struct MealEvaluationCase: Decodable, Sendable, Identifiable {
    /// 시뮬레이터 가짜 해석기가 돌려줄 음식 이름(실기기 평가에서는 쓰지 않는다)
    struct LLMHint: Decodable, Sendable {
        let food: String?
        let foods: [String]?
        let brand: String?
    }
    struct Range: Decodable, Sendable {
        let min: Double
        let max: Double
    }
    struct ExpectedItem: Decodable, Sendable {
        let names: [String]?
        let nameContains: [String]?
        let nameExcludes: [String]?
        let allowProduct: Bool?
        let allowEstimate: Bool?
        let units: [String]?
        let count: Double?
        let kcal: Range
    }
    struct Expect: Decodable, Sendable {
        let items: [ExpectedItem]
    }

    let id: String
    let input: String
    let tags: [String]
    let llm: LLMHint?
    let expect: Expect
    let basis: String
    let confidence: String
}

/// 평가 한 건의 결과
struct MealEvaluationResult: Identifiable {
    enum Verdict: String, CaseIterable {
        case correct = "맞음"
        case outOfRange = "범위 밖"
        case wrongItem = "항목 다름"
        case question = "질문으로 넘어감"
        case error = "오류"
        /// 시뮬레이터 가짜 해석기의 AI 영양 추정값이라 kcal을 판정할 수 없음(실기기 평가에서는 나오지 않는다)
        case pending = "판정 보류"
    }

    struct Food {
        let id: String
        /// DB 자료 이름(AI 영양 추정이면 빈 값)
        let databaseName: String
        /// 기록 이름(업체명이 있으면 "이름 · 업체명")
        let recordedName: String
        let isProduct: Bool
        let isEstimated: Bool
        let unit: String
        let count: Double
        let amount: Double
        let amountUnit: String
        let kcal: Double
        /// 영양값 결정 경로(참고표, 정확 이름, 업체 제품 가운데 값, 비슷한 음식, AI 영양 추정 등)
        let nutritionPath: String
        /// 분량 결정 경로(대표 분량, 제품 총중량, AI 분량 추정 등)
        let portionPath: String
    }

    let evaluationCase: MealEvaluationCase
    let foods: [Food]
    let questions: [String]
    let verdict: Verdict
    let reasons: [String]
    let error: String?

    var id: String { evaluationCase.id }
    var totalKcal: Double { foods.reduce(0) { $0 + $1.kcal } }
}

@MainActor
enum MealEvaluationRunner {
    /// 한 건을 돌린다. 선택지 질문은 첫 선택지(모델이 고른 후보, "맞아요" 등)를 고르고, 수량 질문("얼마나")과 선택지 없는 질문에서는 멈춘다.
    /// - placeholderEstimates: 해석기의 AI 영양 추정값이 가짜(시뮬레이터)라 kcal을 판정하지 않을 때 true
    /// - timeout: 한 건의 최대 시간(실기기 모델이 멈출 때 다음 건으로 넘어가기 위해)
    static func run(_ evaluationCase: MealEvaluationCase, service: AIMealEntryService, catalog: FoodCatalogService,
                    placeholderEstimates: Bool, timeout: Duration? = nil) async -> MealEvaluationResult {
        let capture = MealDebugLog.Capture()
        var questions: [String] = []
        var finalItems: [MealEntryItem]?
        var stopReason: String?
        var errorText: String?

        await MealDebugLog.$capture.withValue(capture) {
            do {
                var analysis = try await withTimeout(timeout) { try await service.analyze(evaluationCase.input) }
                for _ in 0..<6 {
                    switch analysis {
                    case .ready(let items):
                        finalItems = items
                        return
                    case .question(let question):
                        let first = question.choices.first
                        questions.append(question.title + (first.map { " → \($0.title)" } ?? ""))
                        guard !question.title.contains("얼마나"), let first else {
                            stopReason = question.choices.isEmpty ? "선택지 없는 질문" : "수량 질문"
                            return
                        }
                        analysis = try await withTimeout(timeout) { try await service.resolve(first) }
                    }
                }
                stopReason = "질문 반복"
            } catch {
                errorText = "\(error)"
            }
        }

        if let errorText {
            return MealEvaluationResult(evaluationCase: evaluationCase, foods: [], questions: questions, verdict: .error,
                                        reasons: [errorText], error: errorText)
        }
        guard let items = finalItems else {
            return MealEvaluationResult(evaluationCase: evaluationCase, foods: [], questions: questions, verdict: .question,
                                        reasons: [stopReason ?? "질문"], error: nil)
        }
        var foods: [MealEvaluationResult.Food] = []
        for item in items {
            let database = item.nutritionBasis == .estimated ? nil : try? await catalog.food(id: item.food.id)
            foods.append(describe(item, database: database, input: evaluationCase.input, log: capture.lines))
        }
        let (verdict, reasons) = judge(foods, expected: evaluationCase.expect.items, placeholderEstimates: placeholderEstimates)
        return MealEvaluationResult(evaluationCase: evaluationCase, foods: foods, questions: questions, verdict: verdict,
                                    reasons: reasons, error: nil)
    }

    private struct TimedOut: Error, CustomStringConvertible {
        var description: String { "시간 초과" }
    }

    private static func withTimeout<T>(_ timeout: Duration?, _ body: @escaping @MainActor () async throws -> T) async throws -> T {
        guard let timeout else { return try await body() }
        let box = ResultBox<T>()
        let work = Task { @MainActor in box.value = try await body() }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { box.timedOut = true; work.cancel() }
        }
        defer { timer.cancel() }
        do {
            try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        } catch {
            if box.timedOut { throw TimedOut() }
            throw error
        }
        guard let value = box.value else { throw TimedOut() }
        return value
    }

    private final class ResultBox<T> {
        var value: T?
        var timedOut = false
    }

    // MARK: - 결정 경로

    private static func describe(_ item: MealEntryItem, database: FoodCatalogItem?, input: String, log: [String]) -> MealEvaluationResult.Food {
        let food = item.food
        let isEstimated = item.nutritionBasis == .estimated
        // 같은 이름 제품을 고른 경우 기록 항목은 입력 이름으로 바뀌고 업체명은 출처에만 남아서, 업체 제품인지는 DB 자료로 본다.
        let brand = food.brand.isEmpty ? (database?.brand ?? "") : food.brand
        return MealEvaluationResult.Food(
            id: food.id, databaseName: isEstimated ? "" : (database?.name ?? food.name),
            recordedName: brand.isEmpty ? food.name : "\(database?.name ?? food.name) · \(brand)",
            isProduct: !brand.isEmpty, isEstimated: isEstimated,
            unit: food.servingUnit, count: item.count, amount: food.baseAmount * item.count, amountUnit: food.amountUnit,
            kcal: item.nutrition.calories,
            nutritionPath: nutritionPath(item, database: database, input: input, log: log),
            portionPath: portionPath(item))
    }

    /// 영양값을 어디서 정했는지. 서비스의 기록 줄(MealDebugLog)과 기록 항목의 근거·업체명·참고표로 거꾸로 짚는다(앱 결정에는 관여하지 않음).
    static func nutritionPath(_ item: MealEntryItem, database: FoodCatalogItem?, input: String, log: [String]) -> String {
        guard item.nutritionBasis != .estimated else { return "AI 영양 추정" }
        let path = databasePath(item, database: database, input: input, log: log)
        // 참고표의 다른 이름 자료·가까운 음식 고르기(#63 4b, 전 비슷한 음식 질문)에서 고른 자료는 영양 근거가 similarFood다.
        guard item.nutritionBasis == .similarFood else { return path }
        // 가까운 음식 고르기(#63 4b)의 종류 기준 추정은 분류 가운데 값이다.
        if CategoryEstimateCatalog.isCategoryFood(item.food) { return "종류 기준 추정" }
        // 끝말 묶음 추정(#71 4d): 이름이 한 끼 메뉴 끝말로 끝나는 제품 묶음의 가운데 값
        if MealSuffixEstimateCatalog.isSuffixFood(item.food) { return "끝말 묶음 추정" }
        return path == "참고표" ? "참고표(다른 이름 자료)" : "가까운 음식 고르기"
    }

    private static func databasePath(_ item: MealEntryItem, database: FoodCatalogItem?, input: String, log: [String]) -> String {
        let food = item.food
        let brand = food.brand.isEmpty ? (database?.brand ?? "") : food.brand
        let text = log.joined(separator: "\n")
        let compactInput = FoodReferenceCatalog.normalized(input)
        if DrinkReferenceCatalog.entry(forFoodID: food.id) != nil { return "술 표" }
        if text.contains("업체 제품 참고표") && text.contains(food.id) { return "참고표(업체 제품)" }
        if !brand.isEmpty {
            if text.contains("같은 이름 제품") && text.contains(food.id) { return "업체 제품 가운데 값" }
            if text.contains("한 업체 제품") && text.contains(food.id) { return "업체 제품 가운데 값(한 업체)" }
            return "업체 제품"
        }
        let isReference = FoodReferenceCatalog.entries.contains { entry in
            entry.referenceID == food.id && entry.names.contains { compactInput.contains(FoodReferenceCatalog.normalized($0)) }
        }
        if isReference { return "참고표" }
        let databaseKey = FoodReferenceCatalog.normalized(database?.name ?? food.name)
        if !databaseKey.isEmpty && compactInput.contains(databaseKey) { return "정확 이름" }
        if text.contains("분류어가 붙은 같은 이름") && text.contains(food.id) { return "분류어 같은 이름" }
        return "검색 후보"
    }

    static func portionPath(_ item: MealEntryItem) -> String {
        if item.portionNote != nil { return "음식 DB 1인분 중량" }
        switch item.portionBasis {
        case .recorded: return "기록값"
        case .representative: return "대표 분량"
        case .estimated: return "기본 분량"
        case .entered: return "입력 g·mL"
        case .package: return "제품 총중량"
        case .aiEstimated: return "AI 분량 추정"
        }
    }

    // MARK: - 판정

    static func judge(_ foods: [MealEvaluationResult.Food], expected: [MealEvaluationCase.ExpectedItem],
                      placeholderEstimates: Bool) -> (MealEvaluationResult.Verdict, [String]) {
        guard foods.count == expected.count else {
            return (.wrongItem, ["음식 \(foods.count)개(기대 \(expected.count)개)"])
        }
        var wrongItem: [String] = []
        var outOfRange: [String] = []
        var pending: [String] = []
        for (index, pair) in zip(foods, expected).enumerated() {
            let (food, expect) = pair
            let label = expected.count > 1 ? "\(index + 1)번 " : ""
            if let problem = itemProblem(food, expect) {
                wrongItem.append(label + problem)
                continue
            }
            if let units = expect.units, !units.contains(food.unit) {
                outOfRange.append(label + "단위 \(food.unit)(기대 \(units.joined(separator: "/")))")
            }
            // g·mL로 기록된 음식의 수량은 무게라 단위를 적지 않은 기대 수량과 비교하지 않는다(kcal로 본다).
            let isWeight = food.unit == "g" || food.unit == "mL"
            if let count = expect.count, expect.units?.contains(food.unit) ?? !isWeight,
               abs(food.count - count) > 0.001 {
                outOfRange.append(label + "수량 \(food.count.evaluationText)(기대 \(count.evaluationText))")
            }
            if food.isEstimated && placeholderEstimates {
                pending.append(label + "가짜 AI 추정값이라 kcal 판정 안 함")
            } else if food.kcal < expect.kcal.min || food.kcal > expect.kcal.max {
                outOfRange.append(label + "\(Int(food.kcal.rounded()))kcal(기대 \(expect.kcal.min.evaluationText)~\(expect.kcal.max.evaluationText))")
            }
        }
        if !wrongItem.isEmpty { return (.wrongItem, wrongItem + outOfRange) }
        if !outOfRange.isEmpty { return (.outOfRange, outOfRange + pending) }
        if !pending.isEmpty { return (.pending, pending) }
        return (.correct, [])
    }

    private static func itemProblem(_ food: MealEvaluationResult.Food, _ expect: MealEvaluationCase.ExpectedItem) -> String? {
        if food.isEstimated {
            return expect.allowEstimate == true ? nil : "AI 영양 추정(기대: DB 자료)"
        }
        if food.isProduct && expect.allowProduct != true {
            return "업체 제품 \(food.recordedName)(기대: 일반 자료)"
        }
        // 기록 이름은 입력 이름으로 바뀔 수 있어서 DB 자료 이름으로만 비교한다.
        let candidates = [food.databaseName]
        let excluded = expect.nameExcludes?.first { word in candidates.contains { $0.contains(word) } }
        if let excluded { return "\(food.databaseName)(‘\(excluded)’ 들어가면 안 됨)" }
        let matchesName = expect.names?.contains { candidates.contains($0) } ?? false
        let matchesContains = expect.nameContains?.contains { word in candidates.contains { $0.contains(word) } } ?? false
        if expect.names == nil && expect.nameContains == nil { return nil }
        guard matchesName || matchesContains else {
            let wanted = (expect.names ?? []) + (expect.nameContains ?? []).map { "‘\($0)’ 포함" }
            return "\(food.databaseName.isEmpty ? food.recordedName : food.databaseName)(기대 \(wanted.prefix(3).joined(separator: ", ")))"
        }
        return nil
    }

    // MARK: - 보고서

    static func headerLine() -> String {
        "| ID | 입력 | 분류 | 확신도 | 고른 DB 항목 | 결정 경로 | 1인분·개수 | kcal | 기대 kcal | 판정 | 사유 | 질문 |\n|---|---|---|---|---|---|---|---:|---|---|---|---|"
    }

    static func row(_ result: MealEvaluationResult) -> String {
        let c = result.evaluationCase
        let foods = result.foods
        let items = foods.map { food in
            food.isEstimated ? "(AI 추정) \(food.recordedName)" : "\(food.id) \(food.databaseName)\(food.isProduct ? " · \(food.recordedName.components(separatedBy: " · ").dropFirst().joined())" : "")"
        }
        let paths = foods.map { "\($0.nutritionPath) / \($0.portionPath)" }
        let amounts = foods.map { "\($0.count.evaluationText)\($0.unit)(\($0.amount.evaluationText)\($0.amountUnit))" }
        let kcal = foods.map { String(Int($0.kcal.rounded())) }
        let expected = c.expect.items.map { "\($0.kcal.min.evaluationText)~\($0.kcal.max.evaluationText)" }
        let cells = [c.id, c.input, c.tags.joined(separator: "·"), c.confidence,
                     items.joined(separator: " + "), paths.joined(separator: " + "), amounts.joined(separator: " + "),
                     kcal.joined(separator: " + "), expected.joined(separator: " + "), result.verdict.rawValue,
                     result.reasons.joined(separator: "; "), result.questions.joined(separator: " / ")]
        return "| " + cells.map(cell).joined(separator: " | ") + " |"
    }

    static func cell(_ text: String) -> String {
        text.isEmpty ? "-" : text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    /// 요약: 판정별 개수, 경로별 개수(음식 단위), 분류별 맞음 비율, 범위 밖·항목 다름 상위 목록
    static func summary(_ results: [MealEvaluationResult], top: Int = 20) -> String {
        var lines: [String] = []
        let total = results.count
        let correct = results.filter { $0.verdict == .correct }.count
        lines.append("- 전체 \(total)건 중 맞음 \(correct)건(\(percent(correct, total)))")
        lines.append("")
        lines.append("| 판정 | 건수 | 비율 |")
        lines.append("|---|---:|---:|")
        for verdict in MealEvaluationResult.Verdict.allCases {
            let count = results.filter { $0.verdict == verdict }.count
            if count > 0 { lines.append("| \(verdict.rawValue) | \(count) | \(percent(count, total)) |") }
        }
        let foods = results.flatMap(\.foods)
        lines.append("")
        lines.append("경로별 개수(기록까지 간 음식 \(foods.count)개 기준)")
        lines.append("")
        lines.append("| 영양 결정 경로 | 개수 |")
        lines.append("|---|---:|")
        for (path, count) in counted(foods.map(\.nutritionPath)) { lines.append("| \(path) | \(count) |") }
        lines.append("")
        lines.append("| 분량 결정 경로 | 개수 |")
        lines.append("|---|---:|")
        for (path, count) in counted(foods.map(\.portionPath)) { lines.append("| \(path) | \(count) |") }
        lines.append("")
        lines.append("분류별 맞음 비율")
        lines.append("")
        lines.append("| 분류 | 전체 | 맞음 | 비율 |")
        lines.append("|---|---:|---:|---:|")
        let tags = counted(results.compactMap { $0.evaluationCase.tags.first }).map(\.0)
        for tag in tags {
            let group = results.filter { $0.evaluationCase.tags.first == tag }
            let ok = group.filter { $0.verdict == .correct }.count
            lines.append("| \(tag) | \(group.count) | \(ok) | \(percent(ok, group.count)) |")
        }
        let confident = results.filter { $0.evaluationCase.confidence == "확실" }
        let confidentOK = confident.filter { $0.verdict == .correct }.count
        lines.append("")
        lines.append("- 확신도 \"확실\" \(confident.count)건 중 맞음 \(confidentOK)건(\(percent(confidentOK, confident.count)))")
        let misses = results.filter { $0.verdict == .outOfRange || $0.verdict == .wrongItem }
            .sorted { missScore($0) > missScore($1) }
        lines.append("")
        lines.append("범위 밖·항목 다름 상위 \(min(top, misses.count))건(항목 다름 먼저, 그다음 기대 범위에서 벗어난 비율 순)")
        lines.append("")
        lines.append("| ID | 입력 | 판정 | 기록 | kcal | 기대 kcal | 사유 |")
        lines.append("|---|---|---|---|---:|---|---|")
        for result in misses.prefix(top) {
            let c = result.evaluationCase
            let recorded = result.foods.map { $0.isEstimated ? "(AI 추정)" : $0.databaseName }.joined(separator: " + ")
            let expected = c.expect.items.map { "\($0.kcal.min.evaluationText)~\($0.kcal.max.evaluationText)" }.joined(separator: " + ")
            let cells = [c.id, c.input, result.verdict.rawValue, recorded, String(Int(result.totalKcal.rounded())), expected,
                         result.reasons.joined(separator: "; ")]
            lines.append("| " + cells.map(cell).joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    /// 실기기 화면의 "전체 복사"와 시뮬레이터 보고서가 함께 쓰는 본문(요약 + 항목별 표)
    static func report(_ results: [MealEvaluationResult], title: String, notes: [String]) -> String {
        var lines = ["# \(title)", ""]
        lines.append(contentsOf: notes.map { "- \($0)" })
        lines.append("")
        lines.append("## 요약")
        lines.append("")
        lines.append(summary(results))
        lines.append("")
        lines.append("## 항목별 결과")
        lines.append("")
        lines.append(headerLine())
        lines.append(contentsOf: results.map(row))
        return lines.joined(separator: "\n") + "\n"
    }

    private static func missScore(_ result: MealEvaluationResult) -> Double {
        if result.verdict == .wrongItem { return 1000 }
        var worst = 0.0
        for (food, expect) in zip(result.foods, result.evaluationCase.expect.items) {
            let low = expect.kcal.min, high = expect.kcal.max
            if food.kcal > high { worst = max(worst, (food.kcal - high) / max(high, 1)) }
            if food.kcal < low { worst = max(worst, (low - food.kcal) / max(low, 1)) }
        }
        return worst
    }

    private static func counted(_ values: [String]) -> [(String, Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for value in values {
            if counts[value] == nil { order.append(value) }
            counts[value, default: 0] += 1
        }
        return order.map { ($0, counts[$0]!) }.sorted { $0.1 > $1.1 }
    }

    private static func percent(_ part: Int, _ total: Int) -> String {
        total == 0 ? "-" : "\(Int((Double(part) / Double(total) * 100).rounded()))%"
    }
}

private extension Double {
    var evaluationText: String { formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }
}
#endif
