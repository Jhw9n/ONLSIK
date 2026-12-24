import Foundation

/// 업체 제품 값으로 기록한 카드의 "어느 제품 기준" 안내(#61, D4). 저장하지 않는 화면 문구다.
/// - 실제 제품 하나: "영양값은 {업체} {제품} 제품 기준"(제품 이름이 기록 이름과 같으면 "{업체} 제품 기준")
/// - 같은 이름 제품 짝수 개의 가운데 두 제품 평균처럼 실제 제품 하나가 아닌 값: "영양값은 같은 이름 제품 N개 가운데 값 기준"
/// - 이름이 음식으로 끝나는 제품 묶음의 가운데 값(#65): "영양값은 이름이 '{음식}'으로 끝나는 제품 N개 가운데 값 기준"
/// 업체명 줄이기: 법인 표기((주), 주식회사, ㈜, (유), 유한회사, 농업회사법인, 영농조합법인)와 앞뒤 공백을 떼고,
/// 10글자를 넘으면 첫 단어만, 첫 단어도 10글자를 넘으면 앞 10글자 + "…". 제품 이름은 14글자를 넘으면 앞 14글자 + "…".
nonisolated enum ProductBasisText {
    static let brandLimit = 10
    static let productLimit = 14

    private static let corporateMarks = ["농업회사법인", "영농조합법인", "주식회사", "유한회사", "(주)", "㈜", "(유)"]

    static func shortBrand(_ brand: String) -> String {
        var text = brand
        for mark in corporateMarks { text = text.replacingOccurrences(of: mark, with: " ") }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        text = words.joined(separator: " ")
        // 길면 첫 단어(예: "에스피씨삼립식품 대전공장" → 에스피씨삼립식품), 첫 단어도 길면 앞 10글자 + "…"
        if text.count > brandLimit, let first = words.first { text = first }
        return shortened(text, limit: brandLimit)
    }

    static func shortened(_ text: String, limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// 실제 제품 하나의 기준 문구. 업체명이 없으면 제품 이름만 쓴다.
    static func product(brand: String, name: String, recordedName: String) -> String {
        let company = shortBrand(brand)
        let sameName = FoodReferenceCatalog.normalized(name) == FoodReferenceCatalog.normalized(recordedName)
        let product = sameName ? "" : shortened(name, limit: productLimit)
        let label = [company, product].filter { !$0.isEmpty }.joined(separator: " ")
        return note(label.isEmpty ? "업체 제품" : "\(label) 제품")
    }

    /// 같은 이름 제품 N개의 가운데 값(가운데 두 제품 평균) 기준 문구
    static func median(count: Int) -> String {
        note(sameNameMedianBasis(count: count))
    }

    /// 같은 이름 제품 N개의 가운데 값 근거(카드 안내·저장 출처에 함께 쓰는 부분). 예: "같은 이름 제품 48개 가운데 값"
    static func sameNameMedianBasis(count: Int) -> String {
        "같은 이름 제품 \(count)개 가운데 값"
    }

    /// 이름이 음식으로 끝나는 업체 제품 N개의 가운데 값 기준 문구(참고표 생성 항목, #65). 예: "이름이 '컵밥'으로 끝나는 제품 60개 가운데 값"
    /// 끝말이 여러 개인 묶음(참고표 productNameEndings, #95)은 끝말을 모두 적는다.
    static func suffixMedianBasis(endings: [String], count: Int) -> String {
        "이름이 \(endings.map { "'\($0)'" }.joined(separator: "·"))\(MealEntryItem.directionParticle(endings.last ?? "")) 끝나는 제품 \(count)개 가운데 값"
    }

    static func note(_ basis: String) -> String {
        "영양값은 \(basis) 기준"
    }
}
