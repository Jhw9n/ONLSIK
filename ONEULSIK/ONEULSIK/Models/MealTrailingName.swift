import Foundation

/// 뒤쪽 이름 찾기(#75 4f): 이름 앞에 업체명·가게 이름·꾸밈말이 붙어 DB에서 못 찾은 입력(경로 d)에서, 앞 글자를 하나씩 떼며
/// 남은 뒤쪽 이름이 바로 찾아지는지 본다. 앞말이 업체명인지는 판단하지 않는다. 쓰지 않는 조건은 여기 한 곳에 모은다.
nonisolated enum MealTrailingNameRule {
    /// 남은 뒤쪽 이름의 최소 글자 수(정규화 이름 기준). 이보다 짧으면 쓰지 않는다.
    static let minimumTrailingLength = 3
    /// 뗀 앞부분이 남은 뒤쪽 이름보다 길면 쓰지 않는다(앞부분 글자 수 ≤ 뒤쪽 이름 글자 수 × 이 값).
    static let maximumLeadingRatio = 1.0

    /// 뒤쪽 이름이 이 끝말과 같으면 쓰지 않는다: 4d 끝말 묶음 대상(MealSuffixEstimates.json), 4e 정식·백반(MealSetSplits.json)
    static var excludedTrailingNames: Set<String> {
        Set((MealSuffixEstimateCatalog.entries.map(\.suffix) + MealSetSplitCatalog.targets).map(FoodReferenceCatalog.normalized))
    }

    /// 확인할 뒤쪽 이름 후보(가장 긴 것부터). 정규화(공백·기호 제거, 표기 변형 맞춤) 뒤에 앞 글자를 하나씩 뗀다.
    static func trailingNames(of name: String) -> [String] {
        let characters = Array(FoodReferenceCatalog.normalized(name))
        let excluded = excludedTrailingNames
        var names: [String] = []
        for start in 1..<max(characters.count, 1) {
            let leading = start, trailing = characters.count - start
            guard trailing >= minimumTrailingLength, Double(leading) <= Double(trailing) * maximumLeadingRatio else { continue }
            let tail = String(characters[start...])
            if !excluded.contains(tail) { names.append(tail) }
        }
        return names
    }
}
