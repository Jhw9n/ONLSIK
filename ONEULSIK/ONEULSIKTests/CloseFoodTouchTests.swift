import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
@testable import ONEULSIK

/// 가까운 음식 고르기 화면(#63 4b)의 칸을 실제 탭(TouchSynthesizer)으로 누른다: 추천 칸, 종류 기준 추정 칸, 직접 검색하기 칸.
/// 창을 띄우는 묶음이라 운동 환산 창 탭 묶음(ExerciseGameTouchTests)과 같은 상위 묶음에서 차례로 돈다.
extension ExerciseGameTouchTests {
@MainActor
@Suite("가까운 음식 칸 탭")
struct CloseFoodTouch {
    private struct Host<Content: View>: View {
        @Bindable var router: AppRouter
        let content: Content
        var body: some View {
            NavigationStack(path: $router.path) {
                content
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: AppRouteEntry.self) { entry in
                        entry.makeView().toolbar(.hidden, for: .navigationBar)
                    }
            }
            .environment(\.appRouter, router)
        }
    }

    /// 고른 선택지를 적어 두고, 그 선택지의 항목으로 바로 기록하는 분석기
    private final class RecordingAnalyzer: MealEntryAnalyzing {
        var resolved: [String] = []
        func analyze(_ text: String) async throws -> MealEntryAnalysis { throw MealEntryError.invalidResult }
        func resolve(_ choice: MealEntryChoice) async throws -> MealEntryAnalysis {
            resolved.append(choice.id)
            return .ready(choice.closeFood?.preparedItem.map { [$0] } ?? [])
        }
    }

    private static func question() throws -> MealEntryQuestion {
        let input = MealFoodInput(name: "규동", sourceText: "규동", quantity: 1, unit: "인분", brand: "")
        let food = FoodCatalogItem(id: "D101-TEST-0001", name: "소고기덮밥", servingUnit: "인분", servingGrams: 400,
                                   nutrition: NutritionValues(calories: 640, carbohydrateGrams: 90, proteinGrams: 25, fatGrams: 18))
        let item = MealEntryItem(food: food, servingCount: 1, nutritionBasis: .similarFood)
        let category = try #require(CategoryEstimateCatalog.entries.first)
        let categoryItem = MealEntryItem(food: category.food(forInputUnit: "인분"), servingCount: 1, nutritionBasis: .similarFood)
        return MealEntryQuestion(title: CloseFoodTile.questionTitle, explanation: "‘규동’은 음식 DB에 정확한 자료가 없어요", choices: [
            MealEntryChoice(id: "recommended", title: food.name, items: [], selection: MealFoodSelection(input: input, food: food),
                closeFood: CloseFoodTile(kind: .food, badge: CloseFoodTile.aiRecommendedBadge, calorieText: "약 640kcal", unitText: "1인분",
                                         preparedItem: item)),
            MealEntryChoice(id: "category", title: category.title, items: [],
                closeFood: CloseFoodTile(kind: .categoryEstimate(categoryID: category.id), calorieText: "약 100kcal", unitText: "1인분",
                                         preparedItem: categoryItem)),
            MealEntryChoice(id: "direct-search", title: CloseFoodTile.directSearchTitle, items: [],
                closeFood: CloseFoodTile(kind: .directSearch, searchInput: input)),
        ])
    }

    private func window<V: View>(_ view: V) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return window
    }

    private func wait(upTo timeout: Duration, until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
    }

    /// 창 세로선 x에서 조건에 맞는 색이 이어진 구간 중 칸 높이(74pt 안팎)인 것의 가운데 y들.
    /// 테스트 실행 중에는 접근성 트리가 열리지 않아(레이블 0개) + 버튼 탭 테스트(PL01)처럼 화면 색으로 칸을 찾는다.
    private func tileCenters(_ window: UIWindow, x: CGFloat, matches: (Int, Int, Int) -> Bool) -> [CGFloat] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let column = CGRect(x: x, y: 0, width: 1, height: window.bounds.height)
        let image = UIGraphicsImageRenderer(size: column.size, format: format).image { context in
            context.cgContext.translateBy(x: -column.minX, y: 0)
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let cgImage = image.cgImage, cgImage.bitsPerComponent == 8,
              let data = cgImage.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return [] }
        var runs: [(start: Int, end: Int)] = []
        for y in 0..<cgImage.height {
            let i = y * cgImage.bytesPerRow
            // 채널 순서(BGRA·RGBA)와 상관없이 비교할 수 있게 회색·흰색만 본다(세 채널이 거의 같음)
            guard matches(Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2])) else { continue }
            if let last = runs.last, last.end == y - 1 { runs[runs.count - 1].end = y } else { runs.append((y, y)) }
        }
        return runs.filter { (66...80).contains($0.end - $0.start + 1) }.map { CGFloat($0.start + $0.end + 1) / 2 }
    }

    /// 칸 자리: 음식 칸은 흰색(#FFFFFF), 직접 검색 칸은 #F2F3F5. 2열(가로 여백 16, 칸 사이 9)이고, 글자에 걸리지 않게
    /// 칸 오른쪽 안쪽 여백(16pt) 안의 세로선(오른쪽 끝에서 6pt)으로 찾는다.
    private func tilePoint(_ index: Int, in window: UIWindow, search: Bool) -> CGPoint? {
        let width = (window.bounds.width - 32 - 9) / 2
        let x = 16 + width - 6 + (index % 2 == 0 ? 0 : width + 9)
        let centers = search
            ? tileCenters(window, x: x) { r, g, b in abs(r - 243) <= 3 && abs(g - 243) <= 3 && abs(b - 243) <= 4 && max(r, g, b) - min(r, g, b) <= 4 }
            : tileCenters(window, x: x) { r, g, b in r >= 253 && g >= 253 && b >= 253 }
        let row = search ? 0 : index / 2
        return centers.indices.contains(row) ? CGPoint(x: x, y: centers[row]) : nil
    }

    private func tapTile(_ name: String, index: Int, search: Bool = false, in window: UIWindow, until done: () -> Bool) async throws -> String? {
        var point: CGPoint?
        try await wait(upTo: .seconds(5)) { point = tilePoint(index, in: window, search: search); return point != nil }
        guard let point else { return "‘\(name)’ 칸을 찾지 못함" }
        for _ in 0..<2 where !done() {   // 병렬 실행 때 합성 탭이 처리되지 않으면 한 번 더
            try await TouchSynthesizer.tap(point, in: window)
            try await wait(upTo: .seconds(3), until: done)
        }
        return done() ? nil : "‘\(name)’ 칸(\(Int(point.x)), \(Int(point.y)))을 눌러도 진행되지 않음"
    }

    @Test("추천 칸, 종류 기준 추정 칸, 직접 검색하기 칸 탭")
    func tapTiles() async throws {
        let question = try Self.question()
        var failures: [Failure] = []
        var results: [String] = []
        for (index, prefix, id) in [(0, "소고기덮밥", "recommended"), (1, question.choices[1].title, "category")] {
            let analyzer = RecordingAnalyzer()
            let model = MealEntryViewModel(mealType: .lunch, analyzer: analyzer)
            model.configurePreview(text: "규동", phase: .question(question), recentMeals: [])
            let window = try window(Host(router: AppRouter(), content: MealEntryView(previewModel: model)))
            try await Task.sleep(for: .milliseconds(1200))
            if let failure = try await tapTile(prefix, index: index, in: window, until: { analyzer.resolved == [id] }) {
                failures.append(Failure(type: .question, message: failure))
            }
            try await wait(upTo: .seconds(3)) { if case .ready = model.phase { true } else { false } }
            results.append("\(prefix) → \(analyzer.resolved.joined(separator: ","))")
            if case .ready = model.phase {} else { failures.append(Failure(type: .question, message: "\(prefix): 기록 확인으로 가지 않음 \(model.phase)")) }
            window.isHidden = true
        }

        // 직접 검색하기: 검색 화면이 고르기 모드로 열리고 검색어가 입력 이름으로 미리 채워진다.
        let analyzer = RecordingAnalyzer()
        let model = MealEntryViewModel(mealType: .lunch, analyzer: analyzer)
        model.configurePreview(text: "규동", phase: .question(question), recentMeals: [])
        let router = AppRouter()
        let window = try window(Host(router: router, content: MealEntryView(previewModel: model)))
        try await Task.sleep(for: .milliseconds(1200))
        if let failure = try await tapTile(CloseFoodTile.directSearchTitle, index: 2, search: true, in: window, until: { router.routes == [.foodSearch] }) {
            failures.append(Failure(type: .question, message: failure))
        }
        try await Task.sleep(for: .milliseconds(800))
        func textField(in view: UIView) -> UITextField? {
            if let field = view as? UITextField { return field }
            for subview in view.subviews { if let found = textField(in: subview) { return found } }
            return nil
        }
        let query = textField(in: window)?.text ?? ""
        results.append("직접 검색하기 → \(router.routes), 검색어 ‘\(query)’")
        if query != "규동" { failures.append(Failure(type: .question, message: "검색어 ‘\(query)’(기대 규동)")) }
        if !analyzer.resolved.isEmpty { failures.append(Failure(type: .question, message: "검색에서 고르기 전에 분석함 \(analyzer.resolved)")) }
        // 고르지 않고 돌아오면 선택 화면 그대로
        router.popToRoot()
        try await Task.sleep(for: .milliseconds(900))
        if case .question = model.phase {} else { failures.append(Failure(type: .question, message: "돌아온 뒤 선택 화면이 아님 \(model.phase)")) }
        if model.directSearchRequest != nil { failures.append(Failure(type: .question, message: "돌아온 뒤 검색 요청이 남음")) }
        window.isHidden = true

        report(suite: "가까운 음식 칸 탭", id: "CF01", input: "규동 가까운 음식 고르기: 추천·종류 기준 추정·직접 검색하기 칸 탭",
               expected: "추천·종류 칸은 그 선택지로 진행, 직접 검색은 검색(검색어 규동) 열림, 고르지 않고 돌아오면 선택 화면",
               actual: results.joined(separator: " / "), failures: failures)
    }
}
}
