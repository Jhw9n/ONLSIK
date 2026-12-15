import Foundation
import Testing
@testable import ONEULSIK

/// 가까운 음식 고르기 화면(#63 4b): 경로 a~d의 칸 구성·순서, 종류 0이면 직접 검색만, 칸 kcal = 기록값,
/// 종류 기준 추정 카드의 근거 문구, 직접 검색에서 고른 음식이 입력 양과 다른 줄을 지키는지.
@MainActor
@Suite("가까운 음식 고르기")
struct CloseFoodQuestionTests {
    private static func service(_ json: String) throws -> AIMealEntryService {
        let script = try JSONDecoder().decode(MealCase.LLM.self, from: Data(json.utf8))
        return AIMealEntryService(interpreter: FakeMealFoodInterpreter(script: script), catalog: FoodCatalogService())
    }

    private static func describe(_ question: MealEntryQuestion) -> String {
        question.choices.map { choice in
            let tile = choice.closeFood
            return [choice.title, tile?.badge.map { "[\($0)]" }, tile?.calorieText, tile?.unitText].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: " / ")
    }

    private static func isCategory(_ choice: MealEntryChoice) -> Bool {
        if case .categoryEstimate = choice.closeFood?.kind { return true }
        return false
    }

    /// 모든 가까운 음식 화면에 공통인 조건: 칸 4개 이하, 마지막은 직접 검색, 음식 칸은 업체 없는 '음식'
    private static func commonFailures(_ question: MealEntryQuestion) -> [Failure] {
        var failures: [Failure] = []
        if !question.isCloseFoodQuestion || question.title != CloseFoodTile.questionTitle {
            failures.append(Failure(type: .question, message: "가까운 음식 고르기 화면 아님: \(question.title)"))
        }
        if question.choices.count > 4 { failures.append(Failure(type: .question, message: "칸 \(question.choices.count)개")) }
        if question.choices.last?.closeFood?.kind != .directSearch {
            failures.append(Failure(type: .question, message: "마지막 칸이 직접 검색이 아님"))
        }
        // 종류 기준 추정 칸은 DB 후보가 없는 화면(경로 d, 추천 표시 없음)에만 둔다.
        if question.choices.contains(where: { $0.closeFood?.badge != nil }), question.choices.contains(where: isCategory) {
            failures.append(Failure(type: .question, message: "추천이 있는 화면에 종류 기준 추정 칸"))
        }
        for choice in question.choices where choice.closeFood?.kind == .food {
            guard let food = choice.selection?.food else {
                failures.append(Failure(type: .question, message: "\(choice.title): 음식 자료 없음"))
                continue
            }
            // 업체 없는 일반 자료만(가공식품 제외). 원재료성 식품(예: 숯불 메뉴의 원재료 구운것, #57)은 기존처럼 후보가 된다.
            if !food.brand.isEmpty || food.category == "가공식품" {
                failures.append(Failure(type: .question, message: "\(choice.title): 업체 \(food.brand) 분류 \(food.category)"))
            }
        }
        return failures
    }

    /// 칸의 kcal 문구와 그 칸을 골라 기록한 값이 같은지(수량 질문으로 가는 칸은 건너뜀)
    private static func kcalFailures(_ service: AIMealEntryService, _ question: MealEntryQuestion) async throws -> (String, [Failure]) {
        var failures: [Failure] = []
        var shown: [String] = []
        for choice in question.choices {
            guard let tile = choice.closeFood, tile.kind != .directSearch, !tile.needsAmount, let prepared = tile.preparedItem else { continue }
            guard case .ready(let items) = try await service.resolve(choice), let recorded = items.last else {
                failures.append(Failure(type: .calories, message: "\(choice.title): 고른 뒤 바로 기록되지 않음"))
                continue
            }
            let expectedText = AIMealEntryService.tileCalories(recorded.nutrition.calories)
            shown.append("\(choice.title) \(tile.calorieText ?? "-") → \(recorded.displayedCalories)kcal")
            if tile.calorieText != expectedText || abs(prepared.nutrition.calories - recorded.nutrition.calories) > 0.01 {
                failures.append(Failure(type: .calories, message: "\(choice.title): 칸 \(tile.calorieText ?? "-"), 기록 \(recorded.nutrition.calories)"))
            }
            if isCategory(choice), let basis = recorded.food.productNote,
               !(CategoryEstimateCatalog.entries.contains { $0.basisText == basis }) {
                failures.append(Failure(type: .displayText, message: "\(choice.title): 근거 문구 ‘\(basis)’"))
            }
            if isCategory(choice), !recorded.food.source.contains("자료 가운데 값 기준") {
                failures.append(Failure(type: .displayText, message: "\(choice.title): 출처 ‘\(recorded.food.source)’"))
            }
        }
        return (shown.joined(separator: ", "), failures)
    }

    @Test("경로 a: 참고표 대체 항목(옻닭해장국) → [닭백숙 추천, 직접 검색]")
    func pathA() async throws {
        let service = try Self.service(#"{"food":"옻닭해장국"}"#)
        guard case .question(let question) = try await service.analyze("옻닭해장국") else {
            report(suite: "가까운 음식 고르기", id: "CF02", input: "옻닭해장국", expected: "질문", actual: "바로 기록",
                   failures: [Failure(type: .question, message: "질문 없이 기록")])
            return
        }
        var failures = Self.commonFailures(question)
        let titles = question.choices.map(\.title)
        // 2026-12-10 2차: 추천이 있는 화면에는 종류 기준 추정 칸을 두지 않는다(이미 구한 후보만).
        if titles != ["닭백숙", CloseFoodTile.directSearchTitle] {
            failures.append(Failure(type: .question, message: "칸 \(titles)"))
        }
        if question.choices.first?.closeFood?.badge != CloseFoodTile.recommendedBadge {
            failures.append(Failure(type: .question, message: "첫 칸 표시 \(question.choices.first?.closeFood?.badge ?? "없음")"))
        }
        if !question.explanation.contains("옻닭해장국") {
            failures.append(Failure(type: .displayText, message: "안내 ‘\(question.explanation)’"))
        }
        // #69: 나눠 적기 안내는 [직접 검색하기]만 남는 화면에만 붙는다. 경로 a는 기존 문구(참고표 안내) 그대로.
        if question.explanation.contains("나눠 적어") || question.explanation.contains("직접 검색해서") {
            failures.append(Failure(type: .displayText, message: "경로 a 안내가 바뀜 ‘\(question.explanation)’"))
        }
        let (kcal, kcalFailures) = try await Self.kcalFailures(service, question)
        report(suite: "가까운 음식 고르기", id: "CF02", input: "옻닭해장국",
               expected: "닭백숙[추천] 약 482kcal 1인분 / 직접 검색하기, 칸 kcal = 기록값, 안내에 나눠 적기 없음",
               actual: Self.describe(question) + " | " + kcal, failures: failures + kcalFailures)
    }

    @Test("경로 b: 같은 이름 업체 제품보다 꾸밈말을 뗀 일반 음식(양념소갈비) → 첫 후보 추천, 다음 후보")
    func pathB() async throws {
        let service = try Self.service(#"{"food":"양념소갈비"}"#)
        guard case .question(let question) = try await service.analyze("양념소갈비 0.5인분") else {
            report(suite: "가까운 음식 고르기", id: "CF03", input: "양념소갈비 0.5인분", expected: "질문", actual: "바로 기록",
                   failures: [Failure(type: .question, message: "질문 없이 기록")])
            return
        }
        var failures = Self.commonFailures(question)
        let first = question.choices.first
        if first?.closeFood?.badge != CloseFoodTile.recommendedBadge || first?.selection?.food.name.contains("갈비") != true
            || first?.selection?.food.category != "음식" {
            failures.append(Failure(type: .question, message: "첫 칸 \(first?.title ?? "-") \(first?.closeFood?.badge ?? "-")"))
        }
        if question.choices.dropFirst().contains(where: { $0.closeFood?.badge != nil }) {
            failures.append(Failure(type: .question, message: "추천 표시가 둘 이상"))
        }
        let (kcal, kcalFailures) = try await Self.kcalFailures(service, question)
        report(suite: "가까운 음식 고르기", id: "CF03", input: "양념소갈비 0.5인분",
               expected: "갈비 일반 음식[추천], 다음 후보(또는 종류 기준 추정), 직접 검색하기, 칸 kcal = 기록값",
               actual: Self.describe(question) + (kcal.isEmpty ? "" : " | " + kcal), failures: failures + kcalFailures)
    }

    @Test("경로 c: 모델이 이름이 다른 일반 자료를 고름(숯불쭈꾸미 → 주꾸미, 생것) → AI 추천, 1인분 자료 없으면 100g 기준 → 수량 질문")
    func pathC() async throws {
        let service = try Self.service(#"{"food":"숯불쭈꾸미","portion":{"amount":250}}"#)
        guard case .question(let question) = try await service.analyze("숯불쭈꾸미 1인분") else {
            report(suite: "가까운 음식 고르기", id: "CF04", input: "숯불쭈꾸미 1인분", expected: "질문", actual: "바로 기록",
                   failures: [Failure(type: .question, message: "질문 없이 기록")])
            return
        }
        var failures = Self.commonFailures(question)
        guard let first = question.choices.first else { return }
        if first.closeFood?.badge != CloseFoodTile.aiRecommendedBadge || first.selection?.food.name.contains("주꾸미") != true {
            failures.append(Failure(type: .question, message: "첫 칸 \(first.title) \(first.closeFood?.badge ?? "-")"))
        }
        if question.choices.dropFirst().contains(where: { $0.closeFood?.badge != nil }) {
            failures.append(Failure(type: .question, message: "추천 표시가 둘 이상"))
        }
        // 다음 후보는 고른 것을 뺀 같은 후보 목록의 일반 음식(이름이 입력과 겹침), 같은 음식 두 번 없음
        let ids = question.choices.compactMap { $0.closeFood?.kind == .food ? $0.selection?.food.id : nil }
        if Set(ids).count != ids.count { failures.append(Failure(type: .question, message: "같은 음식 칸이 둘")) }
        // 숯불 메뉴 안내(꾸밈말 표 문구)를 그대로 보여 준다
        if !question.explanation.contains("원재료") { failures.append(Failure(type: .displayText, message: "안내 ‘\(question.explanation)’")) }
        // 주꾸미 생것은 1인분 무게 자료가 없어 100g 값을 보여 준다. 고르면 4b 전 비슷한 음식 질문에서 첫 선택지를 고른 것과
        // 같은 흐름(모델 분량 추정 250g)으로 기록한다(1624: 1인분 250g 130kcal, 수량 질문 없음).
        if first.closeFood?.unitText != "100g 기준" {
            failures.append(Failure(type: .question, message: "첫 칸 단위 \(first.closeFood?.unitText ?? "-")"))
        }
        var recorded = "-"
        switch try await service.resolve(first) {
        case .ready(let items):
            let item = items.last
            recorded = item.map { "\($0.count.formatted())\($0.food.servingUnit) \($0.food.baseAmount * $0.count)\($0.food.amountUnit) \($0.displayedCalories)kcal" } ?? "-"
            if item?.count != 1 || item.map({ abs($0.food.baseAmount * $0.count - 250) > 0.5 }) != false || item?.displayedCalories != 130 {
                failures.append(Failure(type: .calories, message: "기록 \(recorded) (기대 1인분 250g 130kcal)"))
            }
        case .question(let next):
            failures.append(Failure(type: .question, message: "칸을 고른 뒤 질문: \(next.title)"))
        }
        report(suite: "가까운 음식 고르기", id: "CF04", input: "숯불쭈꾸미 1인분(가짜 해석기: 첫 후보 선택)",
               expected: "주꾸미, 생것[AI 추천] 100g 기준 → 고르면 4b 전처럼 1인분 250g 130kcal, 다음 후보, 직접 검색하기",
               actual: Self.describe(question) + " | " + question.explanation + " | 기록 " + recorded, failures: failures)
    }

    @Test("경로 d: DB 후보 없음(텐동) → [밥류 기준 추정, 직접 검색], 종류 0이면 직접 검색만", arguments: [
        ("CF05", #"{"food":"텐동","searchTerms":["떡볶이","오징어"],"category":"밥류"}"#, ["밥류 기준 추정", CloseFoodTile.directSearchTitle]),
        ("CF06", #"{"food":"텐동","searchTerms":["떡볶이","오징어"]}"#, [CloseFoodTile.directSearchTitle]),
        ("CF07", #"{"food":"텐동","fail":["category"],"category":"밥류"}"#, [CloseFoodTile.directSearchTitle]),
    ])
    func pathD(_ id: String, _ json: String, _ expected: [String]) async throws {
        let service = try Self.service(json)
        guard case .question(let question) = try await service.analyze("텐동 1인분") else {
            report(suite: "가까운 음식 고르기", id: id, input: "텐동 1인분", expected: expected.joined(separator: ", "), actual: "바로 기록",
                   failures: [Failure(type: .question, message: "질문 없이 기록")])
            return
        }
        var failures = Self.commonFailures(question)
        if question.choices.map(\.title) != expected {
            failures.append(Failure(type: .question, message: "칸 \(question.choices.map(\.title))"))
        }
        if question.choices.contains(where: { $0.closeFood?.badge != nil }) {
            failures.append(Failure(type: .question, message: "DB 후보가 없는데 추천 표시"))
        }
        // #69: 직접 검색만 남으면 나눠 적기 안내, 종류 기준 추정 칸이 있으면 기존 문구 그대로.
        let expectedExplanation = expected == [CloseFoodTile.directSearchTitle]
            ? "‘텐동’은 음식 DB에 정확한 자료가 없어요. 직접 검색해서 가까운 음식을 골라 주세요. 여러 음식이 함께 나온 메뉴라면 입력 칸에 한 줄씩 나눠 적어 주세요."
            : "‘텐동’은 음식 DB에 정확한 자료가 없어요. 고른 음식 기준으로 계산해요"
        if question.explanation != expectedExplanation {
            failures.append(Failure(type: .displayText, message: "안내 ‘\(question.explanation)’ (기대 ‘\(expectedExplanation)’)"))
        }
        let (kcal, kcalFailures) = try await Self.kcalFailures(service, question)
        // 종류 기준 추정 1인분 = 밥류 g 자료의 1인분 열량 가운데 값
        if let category = question.choices.first(where: Self.isCategory), let entry = CategoryEstimateCatalog.entries.first(where: { $0.name == "밥류" }),
           let serving = entry.serving {
            let expectedKcal = serving.nutrition.calories
            if category.closeFood?.calorieText != AIMealEntryService.tileCalories(expectedKcal) {
                failures.append(Failure(type: .calories, message: "종류 칸 \(category.closeFood?.calorieText ?? "-") (기대 \(AIMealEntryService.tileCalories(expectedKcal)))"))
            }
        }
        report(suite: "가까운 음식 고르기", id: id, input: "텐동 1인분 (\(json))", expected: expected.joined(separator: " / ") + " | 안내 ‘\(expectedExplanation)’",
               actual: Self.describe(question) + (kcal.isEmpty ? "" : " | " + kcal) + " | 안내 ‘\(question.explanation)’", failures: failures + kcalFailures)
    }

    @Test("직접 검색에서 고른 음식: 입력 양과 다른 줄을 그대로 둔다")
    func directSearchKeepsAmountAndRows() async throws {
        let service = try Self.service(#"{"foods":["김치찌개","텐동"],"searchTerms":["떡볶이","오징어"]}"#)
        let model = MealEntryViewModel(mealType: .lunch, analyzer: service, analysisTimeout: .seconds(120))
        model.updateText("김치찌개 1인분이랑 텐동 2인분")
        model.submit()
        try await waitUntil { if case .analyzing = model.phase { false } else { true } }
        var failures: [Failure] = []
        var actual = "\(model.phase)"
        if case .question(let question) = model.phase, let search = question.choices.last, search.closeFood?.kind == .directSearch {
            model.select(search)
            if let request = model.directSearchRequest {
                if request.query != "텐동" { failures.append(Failure(type: .question, message: "검색어 ‘\(request.query)’")) }
                let picked = try #require(try await FoodCatalogService().food(id: "D101-017070000-0001"))   // 김치볶음밥
                model.finishDirectSearch(request, picked: picked)
                try await waitUntil { if case .analyzing = model.phase { false } else { true } }
                // 고른 뒤 이어지는 확인 질문(예: 열량 확인)은 첫 선택지(그대로 기록)로 넘긴다.
                for _ in 0..<3 {
                    guard case .question(let next) = model.phase, let first = next.choices.first else { break }
                    model.select(first)
                    try await waitUntil { if case .analyzing = model.phase { false } else { true } }
                }
                actual = "\(model.phase) / " + model.items.map { "\($0.food.name) \($0.count.formatted())\($0.food.servingUnit) \($0.displayedCalories)kcal" }.joined(separator: ", ")
                let names = model.items.map(\.food.name)
                if names.count != 2 || !names[0].contains("김치찌개") {
                    failures.append(Failure(type: .name, message: "다른 줄이 바뀜: \(names)"))
                }
                if let last = model.items.last {
                    if last.food.id != picked.id && !last.food.source.contains(picked.name) && last.food.name != picked.name {
                        failures.append(Failure(type: .name, message: "고른 음식이 아님: \(last.food.name)"))
                    }
                    if last.count != 2 { failures.append(Failure(type: .amount, message: "양 \(last.count)\(last.food.servingUnit) (기대 2인분)")) }
                }
            } else {
                failures.append(Failure(type: .question, message: "직접 검색 요청 없음"))
            }
        } else {
            failures.append(Failure(type: .question, message: "직접 검색 칸이 있는 질문이 아님"))
        }
        report(suite: "가까운 음식 고르기", id: "CF08", input: "김치찌개 1인분이랑 텐동 2인분(텐동: 종류 모름 → 직접 검색에서 김치볶음밥)",
               expected: "김치찌개 그대로, 김치볶음밥 2인분", actual: actual, failures: failures)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(120)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test("경로 d 끝말 묶음(#71): 도시락으로 끝나는 입력 → [가장 길게 맞는 끝말 기준 추정, 직접 검색], 종류 분류 없음", arguments: [
        // 종류를 밥류로 답하게 해도 종류 칸이 나오지 않아야 한다(끝말 묶음이면 종류 분류를 부르지 않음).
        ("CF09", "새치 고기고기 도시락", #"{"food":"새치 고기고기 도시락","category":"밥류"}"#, "고기도시락"),
        ("CF10", "새치 도시락", #"{"food":"새치 도시락"}"#, "도시락"),
    ])
    func pathDSuffix(_ id: String, _ input: String, _ json: String, _ suffix: String) async throws {
        let service = try Self.service(json)
        guard case .question(let question) = try await service.analyze(input) else {
            report(suite: "가까운 음식 고르기", id: id, input: input, expected: "질문", actual: "바로 기록",
                   failures: [Failure(type: .question, message: "질문 없이 기록")])
            return
        }
        var failures = Self.commonFailures(question)
        guard let estimate = MealSuffixEstimateCatalog.entries.first(where: { $0.suffix == suffix }) else {
            report(suite: "가까운 음식 고르기", id: id, input: input, expected: "\(suffix) 묶음", actual: "MealSuffixEstimates.json에 묶음 없음",
                   failures: [Failure(type: .question, message: "묶음 없음")])
            return
        }
        let expectedTitles = ["\(suffix) 기준 추정", CloseFoodTile.directSearchTitle]
        if question.choices.map(\.title) != expectedTitles {
            failures.append(Failure(type: .question, message: "칸 \(question.choices.map(\.title))"))
        }
        if question.choices.contains(where: Self.isCategory) || question.choices.contains(where: { $0.closeFood?.badge != nil }) {
            failures.append(Failure(type: .question, message: "종류 칸이나 추천 표시가 있음"))
        }
        // 칸: 1개 = 포장 무게 가운데 값, kcal 줄 "약 N kcal" + "1개"
        let pieceKcal = estimate.per100g.calories * estimate.pieceAmount / 100
        let tile = question.choices.first?.closeFood
        if tile?.kind != .suffixEstimate(suffix: suffix) || tile?.calorieText != AIMealEntryService.tileCalories(pieceKcal) || tile?.unitText != "1개" {
            failures.append(Failure(type: .calories, message: "칸 \(tile?.calorieText ?? "-") \(tile?.unitText ?? "-") (기대 \(AIMealEntryService.tileCalories(pieceKcal)) 1개)"))
        }
        let particle = AIMealEntryService.topicParticle(input)
        let expectedExplanation = "‘\(input)’\(particle) 음식 DB에 정확한 자료가 없어요. 비슷한 제품 가운데 값으로 대략 계산하거나 직접 검색해 주세요. "
            + "여러 음식이 함께 나온 메뉴라면 입력 칸에 한 줄씩 나눠 적어 주세요."
        if question.explanation != expectedExplanation {
            failures.append(Failure(type: .displayText, message: "안내 ‘\(question.explanation)’"))
        }
        let (kcal, kcalFailures) = try await Self.kcalFailures(service, question)
        // 카드 근거 문구와 저장 출처: "이름이 '{끝말}'(으)로 끝나는 제품 N개 가운데 값으로 추정"
        let basis = "이름이 '\(suffix)'\(MealEntryItem.directionParticle(suffix)) 끝나는 제품 \(estimate.count)개 가운데 값으로 추정"
        if let choice = question.choices.first, case .ready(let items) = try await service.resolve(choice), let item = items.last {
            if item.productNote != basis || !item.food.source.hasSuffix(basis) {
                failures.append(Failure(type: .displayText, message: "근거 ‘\(item.productNote ?? "-")’ 출처 ‘\(item.food.source)’"))
            }
        }
        report(suite: "가까운 음식 고르기", id: id, input: "\(input) (\(json))",
               expected: expectedTitles.joined(separator: " / ") + " | 칸 \(AIMealEntryService.tileCalories(pieceKcal)) 1개 | 근거 ‘\(basis)’ | 안내 ‘\(expectedExplanation)’",
               actual: Self.describe(question) + (kcal.isEmpty ? "" : " | " + kcal) + " | 안내 ‘\(question.explanation)’", failures: failures + kcalFailures)
    }
    @Test("경로 d 뒤쪽 이름(#75 4f): 앞에 업체명·꾸밈말이 붙은 이름 → [뒤쪽 이름 음식(추천), 직접 검색], 띄어쓰기와 상관없이 같음", arguments: [
        // 종류를 구이류·면류로 답하게 해도 종류 칸이 나오지 않아야 한다(뒤쪽 이름을 종류 분류보다 먼저 본다).
        ("CF11", "한솥 고등어구이", #"{"food":"한솥 고등어구이","category":"구이류"}"#, "고등어구이"),
        ("CF12", "한솥고등어구이", #"{"food":"한솥고등어구이","category":"구이류"}"#, "고등어구이"),
        ("CF13", "엽기떡볶이", #"{"food":"엽기떡볶이","category":"면·만두류"}"#, "떡볶이"),
    ])
    func pathDTrailingName(_ id: String, _ input: String, _ json: String, _ trailing: String) async throws {
        let service = try Self.service(json)
        guard case .question(let question) = try await service.analyze(input) else {
            report(suite: "가까운 음식 고르기", id: id, input: input, expected: "질문", actual: "바로 기록",
                   failures: [Failure(type: .question, message: "질문 없이 기록")])
            return
        }
        var failures = Self.commonFailures(question)
        // 추천 칸은 뒤쪽 이름의 참고표 자료(이름 전체 입력과 같은 자료)
        var expectedFood: FoodCatalogItem?
        if let reference = FoodReferenceCatalog.entry(for: trailing) { expectedFood = try await FoodCatalogService().food(id: reference.referenceID) }
        let first = question.choices.first
        if question.choices.count != 2 || first?.closeFood?.kind != .food || first?.closeFood?.badge != CloseFoodTile.recommendedBadge {
            failures.append(Failure(type: .question, message: "칸 \(question.choices.map(\.title)) (기대 [\(trailing) 추천, 직접 검색])"))
        }
        if let expectedFood, first?.selection?.food.id != expectedFood.id {
            failures.append(Failure(type: .name, message: "추천 자료 \(first?.selection?.food.id ?? "-") (기대 \(expectedFood.id))"))
        }
        if first?.selection?.isSimilar != true || first?.selection?.input.name != input {
            failures.append(Failure(type: .name, message: "선택이 비슷한 음식(isSimilar)·입력 이름이 아님"))
        }
        let expectedExplanation = "‘\(input)’\(AIMealEntryService.topicParticle(input)) 음식 DB에 정확한 자료가 없어요. ‘\(trailing)’ 기준으로 계산할 수 있어요. 다르면 직접 검색해 주세요."
        if question.explanation != expectedExplanation {
            failures.append(Failure(type: .displayText, message: "안내 ‘\(question.explanation)’"))
        }
        let (kcal, kcalFailures) = try await Self.kcalFailures(service, question)
        report(suite: "가까운 음식 고르기", id: id, input: "\(input) (\(json))",
               expected: "\(trailing) [추천] / 직접 검색하기 | 안내 ‘\(expectedExplanation)’",
               actual: Self.describe(question) + (kcal.isEmpty ? "" : " | " + kcal) + " | 안내 ‘\(question.explanation)’", failures: failures + kcalFailures)
    }

    @Test("뒤쪽 이름 후보(#75 4f): 가장 긴 것부터, 3글자 미만·앞부분이 더 긴 것·도시락·정식·백반 끝말은 빼고, 띄어쓰기와 상관없음")
    func trailingNameCandidates() {
        let spaced = MealTrailingNameRule.trailingNames(of: "한솥 고등어구이")
        let joined = MealTrailingNameRule.trailingNames(of: "한솥고등어구이")
        var failures: [Failure] = []
        if spaced != joined || spaced != ["솥고등어구이", "고등어구이", "등어구이"] {
            failures.append(Failure(type: .name, message: "\(spaced) / \(joined)"))
        }
        for name in ["와사비김밥", "할머니손맛가득한떡볶이", "새치도시락", "고등어정식"] where MealTrailingNameRule.trailingNames(of: name).contains(where: {
            ["김밥", "떡볶이", "도시락", "정식"].contains($0) }) {
            failures.append(Failure(type: .name, message: "\(name) → \(MealTrailingNameRule.trailingNames(of: name))"))
        }
        report(suite: "가까운 음식 고르기", id: "CF14", input: "한솥 고등어구이 / 한솥고등어구이 / 와사비김밥 / 할머니손맛가득한떡볶이 / 새치도시락 / 고등어정식",
               expected: "솥고등어구이, 고등어구이, 등어구이(둘 다 같음); 김밥(2글자)·떡볶이(앞부분 더 김)·도시락·정식 없음",
               actual: "\(spaced) / \(joined)", failures: failures)
    }

    @Test("정식·백반만 입력(#83): 제품·검색 후보 없이 [직접 검색하기]만, 나눠 적기 안내(#69). 업체 제품 '정식품…'으로 기록하지 않음", arguments: [
        ("CF15", "정식", #"{"food":"정식"}"#),
        ("CF16", "백반", #"{"food":"백반"}"#),
        ("CF17", "정식 1인분", #"{"food":"정식","portion":{"amount":1,"unit":"인분"}}"#),
    ])
    func setMealTargetOnly(_ id: String, _ input: String, _ json: String) async throws {
        let service = try Self.service(json)
        guard case .question(let question) = try await service.analyze(input) else {
            report(suite: "가까운 음식 고르기", id: id, input: input, expected: "질문", actual: "바로 기록",
                   failures: [Failure(type: .question, message: "질문 없이 기록")])
            return
        }
        var failures = Self.commonFailures(question)
        if question.choices.map(\.title) != [CloseFoodTile.directSearchTitle] {
            failures.append(Failure(type: .question, message: "칸 \(question.choices.map(\.title))"))
        }
        let name = MealSetSplitCatalog.targets.first { FoodReferenceCatalog.normalized($0) == FoodReferenceCatalog.normalized(input.split(separator: " ").first.map(String.init) ?? input) } ?? input
        if question.explanation != AIMealEntryService.searchOnlyExplanation(name) {
            failures.append(Failure(type: .displayText, message: "안내 ‘\(question.explanation)’"))
        }
        report(suite: "가까운 음식 고르기", id: id, input: input, expected: "[직접 검색하기]만, 나눠 적기 안내",
               actual: Self.describe(question) + " | 안내 ‘\(question.explanation)’", failures: failures)
    }
}
