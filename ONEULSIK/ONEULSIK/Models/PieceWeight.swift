import Foundation

/// 개수 단위 개당 무게(#57, D2). 음식 이름·단위·1개 무게(g)·근거는 Resource/Data/PieceWeights.json에만 둔다.
/// 개수 단위 계산 순서: 그 음식에 이미 정한 대표 분량(FoodPortion 표·참고표 estimatedPortions) → 이 표
/// → 단품 제품 포장 무게(가공식품 총중량) → AI 분량 추정. g 기준 자료에만 쓴다.
nonisolated struct PieceWeight: Decodable, Sendable {
    let names: [String]
    let unit: String
    let grams: Double
    /// 카드에 보이는 분량 안내. 날짜·결정·출처 메모는 넣지 않는다.
    let displayText: String
    /// 내부 근거(자료집 쪽 번호 등). 화면에 보여주지 않는다.
    let basisNote: String
    /// 1인분이 몇 개인지(선택). 있으면 수량 없는 입력과 "N인분" 입력을 N × 이 개수로 계산한다(#57, 예: 양꼬치 1인분 10꼬치).
    let servingCount: Double?
    /// 1인분 계산일 때 카드에 보이는 분량 안내(개수가 보이게, g 숫자 없이). servingCount와 함께 있어야 한다.
    let servingDisplayText: String?

    var isValid: Bool {
        !names.isEmpty && !unit.isEmpty && grams.isFinite && (1...1000).contains(grams)
            && !displayText.isEmpty && !basisNote.isEmpty
            && (servingCount == nil) == (servingDisplayText?.isEmpty ?? true)
            && (servingCount.map { $0.isFinite && (1...100).contains($0) } ?? true)
    }
}

nonisolated enum PieceWeightCatalog {
    private struct File: Decodable { let entries: [PieceWeight] }

    static let entries: [PieceWeight] = {
        guard let url = Bundle.main.url(forResource: "PieceWeights", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.entries.filter(\.isValid)
    }()

    /// 입력 이름(없으면 DB 이름)의 개당 무게. unit을 주면 그 단위의 값만.
    static func entry(forName name: String, foodName: String? = nil, unit: String? = nil) -> PieceWeight? {
        let keys = [name, foodName].compactMap { $0 }.map(FoodReferenceCatalog.normalized).filter { !$0.isEmpty }
        for key in keys {
            if let entry = entries.first(where: { entry in
                (unit == nil || entry.unit == unit) && entry.names.contains { FoodReferenceCatalog.normalized($0) == key }
            }) { return entry }
        }
        return nil
    }

    /// 1인분 개수가 정해진 개당 무게(단위와 상관없이 이름으로 찾는다)
    static func servingEntry(forName name: String, foodName: String? = nil) -> PieceWeight? {
        guard let entry = entry(forName: name, foodName: foodName), entry.servingCount != nil else { return nil }
        return entry
    }

    /// 1인분 분량 안내 문구인지(수량 가정 안내를 1인분으로 쓰기 위해)
    static func isServingNote(_ text: String?) -> Bool {
        guard let text else { return false }
        return entries.contains { $0.servingDisplayText == text }
    }
}

/// 곱빼기처럼 양을 늘려 주문하는 말(#57). 말·배수·적용할 음식 이름 끝말은 Resource/Data/LargeServings.json에만 둔다.
nonisolated struct LargeServing: Decodable, Sendable {
    let words: [String]
    let multiplier: Double
    let appliesToNameSuffixes: [String]
    let basisNote: String
}

nonisolated enum LargeServingCatalog {
    private struct File: Decodable { let entries: [LargeServing] }

    static let entries: [LargeServing] = {
        guard let url = Bundle.main.url(forResource: "LargeServings", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.entries.filter { !$0.words.isEmpty && $0.multiplier.isFinite && (1...3).contains($0.multiplier) }
    }()

    /// 모든 말(긴 것부터). 음식 이름 끝에 붙은 말을 뗄 때 쓴다.
    static var words: [String] { entries.flatMap(\.words).sorted { $0.count > $1.count } }

    /// text에 양을 늘리는 말이 있고 음식 이름이 적용 대상(면·밥 요리)이면 배수
    static func multiplier(in text: String, foodName: String) -> Double? {
        let compactText = text.filter { !$0.isWhitespace }
        let name = FoodReferenceCatalog.normalized(foodName)
        return entries.first { entry in
            entry.words.contains(where: compactText.contains)
                && entry.appliesToNameSuffixes.contains { name.hasSuffix(FoodReferenceCatalog.normalized($0)) }
        }?.multiplier
    }
}
