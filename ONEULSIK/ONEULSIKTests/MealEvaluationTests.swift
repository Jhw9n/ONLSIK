import Foundation
import Testing
@testable import ONEULSIK

/// 검색 정확도 평가(#53). 평가 세트(Resource/Evaluation/EvaluationSet.json) 전체를 AI 식사 입력 흐름으로 돌려 항목별 결과를 표로 남긴다.
/// 기준선 측정용이라 판정이 기대와 달라도 테스트 실패로 치지 않고, 회귀 테스트 보고서(TestResultRecorder)에도 넣지 않는다.
/// Scripts/run_eval.sh가 ONEULSIK_EVAL_OUTPUT(보고서 경로)을 넘길 때만 실행되며, 평소의 run_tests.sh에서는 건너뛴다.
///
/// 가짜 해석기(FakeMealFoodInterpreter) 조건
/// - 음식 이름: 평가 항목의 llm.food(또는 llm.foods, llm.brand)를 돌려준다. 분량은 앱이 원문에서 다시 파싱한다.
/// - 분량 추정: 하지 않는다(portionUnknown). 앱의 대표 분량·참고표·1인분 중량이 없으면 대체 분량이나 수량 질문으로 간다.
/// - 후보 선택: 첫 후보. 검색어: 없음.
/// - AI 영양 추정: 같은 가짜 값(100g당 150kcal, 1단위 200g)을 돌려준다. 경로는 세지만 kcal은 "판정 보류"로 둔다.
@MainActor
@Suite("검색 정확도 평가")
struct MealEvaluationTests {
    private static let environment = ProcessInfo.processInfo.environment

    private static let placeholderEstimate = MealCase.LLM.Estimate(
        referenceFood: "평가용 가짜 추정", amount: 200, amountUnit: "g",
        calories: 150, carbohydrate: 20, protein: 8, fat: 4.5, ingredients: "평가용 가짜 추정")

    @Test("평가 세트 파일을 읽을 수 있고 ID가 겹치지 않음")
    func setIsReadable() throws {
        let set = try MealEvaluationSet.load()
        let ids = set.cases.map(\.id)
        #expect(!ids.isEmpty)
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { $0.hasPrefix("E") })
        let existing = Set(RegressionCases.shared.meals.map(\.id))
        #expect(existing.isDisjoint(with: ids))
    }

    @Test(.enabled(if: environment["ONEULSIK_EVAL_OUTPUT"] != nil))
    func evaluate() async throws {
        let set = try MealEvaluationSet.load()
        let catalog = FoodCatalogService()
        var results: [MealEvaluationResult] = []
        for evaluationCase in set.cases {
            let hint = evaluationCase.llm
            let script = MealCase.LLM(food: hint?.food ?? evaluationCase.input, brand: hint?.brand, portion: nil, pick: nil,
                                      estimate: Self.placeholderEstimate, foods: hint?.foods)
            let service = AIMealEntryService(interpreter: FakeMealFoodInterpreter(script: script), catalog: catalog)
            results.append(await MealEvaluationRunner.run(evaluationCase, service: service, catalog: catalog, placeholderEstimates: true))
        }
        let notes = [
            "실행 환경: 시뮬레이터, 가짜 해석기(실기기 미확인). 음식 이름은 평가 항목의 llm 값, 분량 추정 없음, 첫 후보 선택, 검색어 없음",
            "AI 영양 추정은 가짜 값(100g당 150kcal)이라 그 음식의 kcal은 판정하지 않음(\"판정 보류\")",
            "질문: 선택지 질문은 첫 선택지를 고르고, 수량 질문(\"얼마나\")과 선택지 없는 질문에서 멈춤(\"질문으로 넘어감\")",
            "판정 순서: 오류 → 질문으로 넘어감 → 항목 다름(음식 수·DB 이름·업체 제품·AI 추정 허용 여부) → 범위 밖(단위·수량·kcal) → 맞음",
        ] + (Self.environment["ONEULSIK_EVAL_NOTES"].map { $0.components(separatedBy: "\n") } ?? [])
        let text = MealEvaluationRunner.report(results, title: Self.environment["ONEULSIK_EVAL_TITLE"] ?? "검색 정확도 평가", notes: notes)
        try text.write(toFile: Self.environment["ONEULSIK_EVAL_OUTPUT"]!, atomically: true, encoding: .utf8)
    }
}
