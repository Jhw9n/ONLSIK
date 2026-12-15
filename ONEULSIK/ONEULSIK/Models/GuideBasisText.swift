import Foundation

/// 참고표 sameNameMedian.guideSource로 「외식 영양성분 자료집」 100g당 값을 쓴 기록의 근거 문구·저장 출처(#79).
/// guideSource 형식: "{기관} 「{자료집 이름}」 {권(연도)} {쪽}쪽 {음식 이름} {제공량 이름} {제공량} {열량}kcal"
/// (예: "식약처 「외식 영양성분 자료집」 제2권(2013) 14쪽 고등어구이 1중간접시 250g 668kcal").
/// - 카드: "영양값은 {자료집 이름} {권(연도)} {음식 이름} 기준"(ProductBasisText.note와 같은 틀)
/// - 저장 출처: "{기관} 「{자료집 이름}」 {권(연도)} · {음식 이름} 영양값 기준"(다른 기록과 같은 "{출처} · {이름} 영양값 기준" 형식)
/// 음식 이름은 guideSource에서 읽는다. 형식이 다른 guideSource(예: 음식 DB 외식 메뉴 가운데 값)는 nil이라 기존 문구 그대로다.
nonisolated struct GuideBasisText: Equatable {
    let publisher: String
    let title: String
    let volume: String
    let foodName: String

    private static let pattern = #/^(?<publisher>\S+)\s+「(?<title>[^」]+)」\s*(?<volume>제\d+권\(\d{4}\))\s+\d+쪽\s+(?<food>.+?)\s+\d\S*\s+[\d.,]+(?:g|mL)\s+[\d.,]+kcal$/#

    init?(guideSource: String) {
        guard let match = guideSource.trimmingCharacters(in: .whitespaces).wholeMatch(of: Self.pattern) else { return nil }
        publisher = String(match.publisher)
        title = String(match.title)
        volume = String(match.volume)
        foodName = String(match.food)
    }

    /// 카드 근거 문구. 예: "영양값은 외식 영양성분 자료집 제2권(2013) 고등어구이 기준"
    var cardNote: String { ProductBasisText.note("\(title) \(volume) \(foodName)") }

    /// 기록에 남기는 영양정보 출처. 예: "식약처 「외식 영양성분 자료집」 제2권(2013) · 고등어구이 영양값 기준"
    var source: String { "\(publisher) 「\(title)」 \(volume) · \(foodName) 영양값 기준" }
}
