import Foundation

/// 종류 질문("어떤 ○○를 드셨나요?", Resource/Data/KindQuestions.json, #59).
/// 음식 이름·선택지·DB 이름은 데이터 파일에만 둔다.
nonisolated struct KindQuestion: Decodable, Sendable {
    nonisolated struct Option: Decodable, Sendable {
        let title: String
        let subtitle: String?
        /// 이 선택지로 쓸 DB 음식 이름(정규화해 비교)
        let foodNames: [String]
    }

    let name: String
    let title: String
    let explanation: String
    let options: [Option]
    let basisNote: String

    var isValid: Bool {
        !name.isEmpty && !title.isEmpty && !explanation.isEmpty && options.count >= 2 && !basisNote.isEmpty
            && options.allSatisfy { !$0.title.isEmpty && !$0.foodNames.isEmpty }
    }
}

nonisolated enum KindQuestionCatalog {
    private struct File: Decodable { let entries: [KindQuestion] }

    static let entries: [KindQuestion] = {
        guard let url = Bundle.main.url(forResource: "KindQuestions", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.entries.filter(\.isValid)
    }()

    static func entry(for name: String) -> KindQuestion? {
        let key = FoodReferenceCatalog.normalized(name)
        return entries.first { FoodReferenceCatalog.normalized($0.name) == key }
    }
}
