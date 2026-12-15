import Foundation

/// 정식·백반 나누기(Resource/Data/MealSetSplits.json, 2026-12-11, #73 4e).
/// 이름이 대상 끝말(예: 정식)로 끝나고 끝말을 뺀 앞부분이 있으면 [앞부분 음식, 밥]으로 나눠 각각 기존 경로로 기록한다.
/// 반찬은 넣지 않고 밥 카드에 안내한다. 끝말·밥 이름·안내 문구는 JSON에만 둔다.
nonisolated enum MealSetSplitCatalog {
    struct Rice: Decodable, Sendable {
        let name: String
        let quantity: Double
        let unit: String
    }

    private struct File: Decodable {
        let targets: [String]
        let rice: Rice
        let noteFormat: String
        let riceCategoryCodes: [String]?
    }

    private static let file: File? = {
        guard let url = Bundle.main.url(forResource: "MealSetSplits", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(File.self, from: data)
    }()

    static var targets: [String] { file?.targets ?? [] }
    static var rice: Rice? { file?.rice }

    /// 이미 밥이 든 음식인지(정해진 음식 자료의 식품대분류코드가 riceCategoryCodes, 예: 밥류 01). 그러면 밥을 붙이지 않는다.
    static func isRiceDish(_ food: FoodCatalogItem) -> Bool {
        guard let code = CategoryEstimateCatalog.entry(for: food)?.code else { return false }
        return (file?.riceCategoryCodes ?? []).contains(code)
    }

    /// 밥 카드 안내(예: "‘고등어구이 정식’의 밥을 따로 기록했어요. 반찬은 포함하지 않았어요.")
    static func note(input: String) -> String? {
        file?.noteFormat.replacingOccurrences(of: "{input}", with: input)
    }

    /// 이름이 대상 끝말 그 자체인지(정규화 비교, 예: "정식", "백 반"). 그러면 무엇이 나왔는지 몰라 제품·검색 후보로 기록하지 않는다(#83).
    static func isTargetOnly(_ name: String) -> Bool {
        let key = FoodReferenceCatalog.normalized(name)
        return !key.isEmpty && targets.contains { FoodReferenceCatalog.normalized($0) == key }
    }

    /// 이름이 대상 끝말로 끝나면(정규화 비교, 공백 무시) 끝말과 그 앞 공백을 뗀 앞부분. 앞부분이 비면 nil.
    static func front(of name: String) -> String? {
        let key = FoodReferenceCatalog.normalized(name)
        for target in targets {
            let suffix = FoodReferenceCatalog.normalized(target)
            guard !suffix.isEmpty, key.hasSuffix(suffix), key.count > suffix.count else { continue }
            let pattern = "\\s*" + target.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s*") + "\\s*$"
            guard let range = name.range(of: pattern, options: .regularExpression) else { continue }
            let front = name[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !FoodReferenceCatalog.normalized(front).isEmpty { return front }
        }
        return nil
    }
}
