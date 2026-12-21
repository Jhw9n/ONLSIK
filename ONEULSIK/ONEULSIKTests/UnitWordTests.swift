import Foundation
import Testing
@testable import ONEULSIK

/// 원문 단위 읽기(MealInputGrounding): '알'은 낱개 단위라 '개'로 읽는다(#89, 2026-12-21 사용자 결정).
/// 숫자 바로 뒤의 '알'만 단위이고, 메추리알·알탕처럼 이름에 든 '알'은 그대로 이름이다.
@MainActor
@Suite("단위 '알'")
struct UnitWordTests {
    @Test("이름 + 수량 + 단위", arguments: [
        ("젤리 3알", "젤리", 3.0, "개"),
        ("아몬드 10알", "아몬드", 10.0, "개"),
        ("젤리 한 알", "젤리", 1.0, "개"),
        ("메추리알 2개", "메추리알", 2.0, "개"),
        ("알탕 1인분", "알탕", 1.0, "인분"),
    ])
    func singleFood(_ text: String, _ name: String, _ quantity: Double, _ unit: String) throws {
        let food = try #require(MealInputGrounding.singleFoodWithAmount(in: text))
        #expect(food.name == name)
        #expect(food.quantity == quantity)
        #expect(food.unit == unit)
        #expect(food.isValid)
    }

    @Test("수량 질문 답")
    func portionAnswer() throws {
        let answer = try #require(MealInputGrounding.portionAnswer("3알", defaultUnit: "인분"))
        #expect(answer.quantity == 3)
        #expect(answer.unit == "개")
    }
}
