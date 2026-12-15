import Foundation
import Testing
@testable import ONEULSIK

/// 자료집 값 근거 문구(#79): 참고표 sameNameMedian.guideSource로 「외식 영양성분 자료집」 100g당 값을 쓴 기록은
/// 카드 근거 문구와 저장 출처가 음식 DB 자료 이름이 아니라 자료집을 보여 준다. 같은 이름 자료 가운데 값(D5, guideSource 없음)과
/// 자료집이 아닌 guideSource(음식 DB 외식 메뉴 가운데 값)는 그대로다. 영양값·분량은 바꾸지 않는다.
@MainActor
@Suite("자료집 값 근거 문구")
struct GuideBasisTextTests {
    private static func service(_ name: String) throws -> AIMealEntryService {
        let script = try JSONDecoder().decode(MealCase.LLM.self, from: Data(#"{"food":"\#(name)"}"#.utf8))
        return AIMealEntryService(interpreter: FakeMealFoodInterpreter(script: script), catalog: FoodCatalogService())
    }

    /// 입력을 기록까지 진행한다(질문이 나오면 첫 선택지).
    private static func record(_ input: String) async throws -> MealEntryItem? {
        let service = try service(input)
        var result = try await service.analyze(input)
        if case .question(let question) = result, let first = question.choices.first { result = try await service.resolve(first) }
        guard case .ready(let items) = result else { return nil }
        return items.first
    }

    private static func describe(_ item: MealEntryItem?) -> String {
        guard let item else { return "기록 안 됨" }
        return "\(item.food.name) \(item.nutrition.calories.formatted(.number.precision(.fractionLength(0...1))))kcal | 출처 \(item.food.source) | 카드 \(item.basisDescription ?? "-")"
    }

    /// 입력 이름의 참고표에 적힌 자료집 문구(테스트가 음식 이름을 따로 적지 않고 guideSource에서 읽는다)
    private static func guide(for name: String) -> GuideBasisText? {
        FoodReferenceCatalog.entry(for: name)?.sameNameMedian?.guideSource.flatMap { GuideBasisText(guideSource: $0) }
    }

    @Test func guideSourcesParse() {
        var failures: [Failure] = []
        var parsed: [String] = []
        for entry in FoodReferenceCatalog.entries {
            guard let source = entry.sameNameMedian?.guideSource else { continue }
            let guide = GuideBasisText(guideSource: source)
            let isGuideBook = source.contains("「")
            if isGuideBook, guide == nil { failures.append(Failure(type: .displayText, message: "\(entry.name): 해석 못 함 ‘\(source)’")) }
            if !isGuideBook, guide != nil { failures.append(Failure(type: .displayText, message: "\(entry.name): 자료집 아닌데 해석함 ‘\(source)’")) }
            parsed.append("\(entry.name) → \(guide?.cardNote ?? "그대로")")
        }
        let example = GuideBasisText(guideSource: "식약처 「외식 영양성분 자료집」 제2권(2013) 188쪽 돼지고기 수육 1중간접시 300g 1,206kcal")
        if example?.cardNote != "영양값은 외식 영양성분 자료집 제2권(2013) 돼지고기 수육 기준"
            || example?.source != "식약처 「외식 영양성분 자료집」 제2권(2013) · 돼지고기 수육 영양값 기준" {
            failures.append(Failure(type: .displayText, message: "형식 다름: \(example?.cardNote ?? "nil") / \(example?.source ?? "nil")"))
        }
        report(suite: "자료집 값 근거 문구", id: "GB01", input: "참고표 guideSource 전체",
               expected: "「자료집」 guideSource는 모두 해석, 그 밖의 guideSource는 그대로; 띄어쓴 음식 이름(돼지고기 수육) 그대로",
               actual: parsed.joined(separator: " / "), failures: failures)
    }

    /// 자료집 값을 쓰는 참고표 이름과 별칭, 참고표에 없는 이름(같은 자료를 가리키는 참고표가 모두 같은 값)
    @Test(arguments: [("GB02", "고등어구이", "고등어구이"), ("GB03", "석쇠고등어구이", "석쇠고등어구이"), ("GB04", "숯불고등어 1인분", "고등어구이"),
                      ("GB05", "보쌈", "보쌈"), ("GB06", "돼지고기보쌈", "보쌈"), ("GB07", "간장돼지갈비구이", "간장돼지갈비구이"),
                      ("GB08", "한솥 고등어구이", "고등어구이")])
    func guideValueRecords(id: String, input: String, referenceName: String) async throws {
        let item = try await Self.record(input)
        var failures: [Failure] = []
        let guide = try #require(Self.guide(for: referenceName))
        if item?.basisDescription?.contains(guide.cardNote) != true {
            failures.append(Failure(type: .displayText, message: "카드에 ‘\(guide.cardNote)’ 없음"))
        }
        if item?.food.source != guide.source { failures.append(Failure(type: .displayText, message: "출처가 ‘\(guide.source)’ 아님")) }
        report(suite: "자료집 값 근거 문구", id: id, input: input, expected: "카드 ‘\(guide.cardNote)’, 출처 ‘\(guide.source)’",
               actual: Self.describe(item), failures: failures)
    }

    /// 직접 검색에서 자료집 값 자료를 고른 기록(MealEntryViewModel.finishDirectSearch와 같은 선택)
    @Test func directSearchPick() async throws {
        let guide = try #require(Self.guide(for: "고등어구이"))
        let reference = try #require(FoodReferenceCatalog.entry(for: "고등어구이"))
        let food = try #require(try await FoodCatalogService().food(id: reference.referenceID))
        let input = MealFoodInput(name: "구운 생선", sourceText: "구운 생선", quantity: 1, unit: "인분", brand: "")
        let choice = MealEntryChoice(id: "direct-search-\(food.id)", title: food.recordedName, items: [],
            selection: MealFoodSelection(input: input, food: food, isProductConfirmed: true), remainingFoods: [])
        var item: MealEntryItem?
        if case .ready(let items) = try await Self.service("구운 생선").resolve(choice) { item = items.first }
        var failures: [Failure] = []
        if item?.basisDescription?.contains(guide.cardNote) != true || item?.food.source != guide.source {
            failures.append(Failure(type: .displayText, message: "자료집 문구·출처 아님"))
        }
        report(suite: "자료집 값 근거 문구", id: "GB09", input: "구운 생선 → 직접 검색 \(food.recordedName)",
               expected: "카드 ‘\(guide.cardNote)’, 출처 ‘\(guide.source)’", actual: Self.describe(item), failures: failures)
    }

    /// 같은 이름 자료 가운데 값(D5)과 자료집이 아닌 guideSource(음식 DB 외식 메뉴 가운데 값)는 문구·출처 그대로
    @Test(arguments: [("GB10", "부대찌개"), ("GB11", "소불고기"), ("GB12", "미국식 핫도그")])
    func otherMediansUnchanged(id: String, input: String) async throws {
        let item = try await Self.record(input)
        var failures: [Failure] = []
        if item == nil { failures.append(Failure(type: .error, message: "기록 안 됨")) }
        if item?.food.source.contains("「") == true || item?.basisDescription?.contains("자료집") == true {
            failures.append(Failure(type: .displayText, message: "자료집 문구가 붙음"))
        }
        report(suite: "자료집 값 근거 문구", id: id, input: input, expected: "자료집 문구·출처 없음(기존 그대로)",
               actual: Self.describe(item), failures: failures)
    }
}
