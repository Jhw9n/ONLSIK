import Foundation
import Testing
@testable import ONEULSIK

/// 종류 분류 프롬프트(#65 4c): 분류 목록 [번호. 분류 이름: 예시들]과 0 규칙의 예가 CategoryEstimates.json 내용으로 만들어지는지.
/// JSON을 직접 읽어 기대 문자열을 만들고 앱이 만든 문자열과 비교한다(Swift에 분류 이름·예시를 쓰지 않는다).
@MainActor
@Suite("종류 분류 프롬프트")
struct CategoryPromptTests {
    private struct File: Decodable {
        struct Category: Decodable { let id: Int; let name: String; let examples: [String] }
        struct Unknown: Decodable { let words: [String] }
        let categories: [Category]
        let unknownExamples: Unknown
    }

    @Test("분류 목록·0 규칙이 JSON 내용으로 만들어짐")
    func promptFromJSON() throws {
        var failures: [Failure] = []
        let url = try #require(Bundle.main.url(forResource: "CategoryEstimates", withExtension: "json"))
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        let expectedLines = file.categories.map { "[\($0.id). \($0.name): \($0.examples.joined(separator: ", "))]" }
            + ["[0. 모름: \(file.unknownExamples.words.joined(separator: ", "))]"]
        let list = CategoryEstimateCatalog.classificationList(CategoryEstimateCatalog.entries)
        if list != expectedLines.joined(separator: "\n") {
            failures.append(Failure(type: .displayText, message: "목록이 JSON과 다름:\n\(list)"))
        }
        for category in file.categories where !(5...8).contains(category.examples.count) {
            failures.append(Failure(type: .displayText, message: "\(category.name) 예시 \(category.examples.count)개(기대 5~8)"))
        }
        if file.unknownExamples.words.isEmpty { failures.append(Failure(type: .displayText, message: "0 예시 없음")) }
        let instructions = CategoryEstimateCatalog.classificationInstructions()
        for word in file.unknownExamples.words where !instructions.contains(word) {
            failures.append(Failure(type: .displayText, message: "지시문에 0 예시 ‘\(word)’ 없음"))
        }
        let prompt = CategoryEstimateCatalog.classificationPrompt(name: "리조또", sourceText: "리조또", details: "",
                                                                  categories: CategoryEstimateCatalog.entries)
        if !prompt.hasSuffix("Categories:\n" + list) || !prompt.hasPrefix("Food: 리조또\n") {
            failures.append(Failure(type: .displayText, message: "입력 문자열 형식: \(prompt.prefix(80))"))
        }
        // guided generation 범위는 0~분류 수 그대로(목록 번호는 1부터 빈틈없이)
        if file.categories.map(\.id) != Array(1...file.categories.count) {
            failures.append(Failure(type: .displayText, message: "분류 번호 \(file.categories.map(\.id))"))
        }
        report(suite: "종류 분류 프롬프트", id: "CP01", input: "CategoryEstimates.json(분류 \(file.categories.count)개, 0 예시 \(file.unknownExamples.words.count)개)",
               expected: "줄마다 [번호. 분류 이름: 예시들], 마지막 [0. 모름: 예], 지시문에 0 예, 분류 예시 5~8개",
               actual: list.split(separator: "\n").prefix(2).joined(separator: " / ") + " … " + (list.split(separator: "\n").last.map(String.init) ?? ""),
               failures: failures)
        #expect(failures.isEmpty)
    }
}
