import Foundation

/// 원료 제품 제외(#57, D3). 같은 이름 업체 제품의 가운데 값·한 업체 제품 묶음·제품 후보에서 요리가 아닌 원료성 제품
/// (양념육·생고기, 소스·조미료, 장류, 식용유지 등)을 뺀다. 분류 목록과 이유는 Resource/Data/ExcludedProductCategories.json에만 둔다.
/// 입력이 원료 자체를 뜻하면(입력 이름이 그 분류의 keepWhenInputEndsWith 말로 끝나면, 예: "양념육", "소불고기 양념") 빼지 않는다.
nonisolated struct ExcludedProductCategory: Decodable, Sendable {
    let code: Int
    let major: String
    let middle: String
    let minor: String
    let reason: String
    let keepWhenInputEndsWith: [String]
}

nonisolated enum ExcludedProductCategoryCatalog {
    private struct File: Decodable { let categories: [ExcludedProductCategory] }

    private static let categories: [Int: ExcludedProductCategory] = {
        guard let url = Bundle.main.url(forResource: "ExcludedProductCategories", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [:] }
        return Dictionary(file.categories.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
    }()

    /// 표에 든 분류 수(점검용)
    static var count: Int { categories.count }

    /// 입력 이름으로 찾은 제품이 요리가 아닌 원료라 빼야 하는지
    static func excludes(_ food: FoodCatalogItem, inputName: String) -> Bool {
        guard let code = food.categoryCode, let category = categories[code] else { return false }
        let name = FoodReferenceCatalog.normalized(inputName)
        return !category.keepWhenInputEndsWith.contains { name.hasSuffix(FoodReferenceCatalog.normalized($0)) }
    }
}
