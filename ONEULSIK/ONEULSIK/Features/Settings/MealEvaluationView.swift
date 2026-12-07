#if DEBUG
import SwiftUI
import UIKit

/// 설정 > 전시 > 평가 세트 실행(#53, Debug 빌드 전용). 평가 세트 전체를 기기 안 AI(AppleMealFoodInterpreter)로 돌려
/// 시뮬레이터 평가와 같은 열의 결과를 만들고 전체 복사한다. 식사 기록과 검색 개선 기록은 저장하지 않는다.
/// 선택지 질문은 첫 선택지를 고르고, 수량 질문과 선택지 없는 질문에서는 그 항목을 멈춘다(시뮬레이터 평가와 같은 규칙).
struct MealEvaluationView: View {
    let onBack: () -> Void

    @State private var cases: [MealEvaluationCase] = []
    @State private var results: [MealEvaluationResult] = []
    @State private var runTask: Task<Void, Never>?
    @State private var loadError: String?
    @State private var startedAt: Date?
    @State private var copied = false

    private var isRunning: Bool { runTask != nil }

    var body: some View {
        VStack(spacing: 0) {
            header

            HStack(spacing: 12) {
                Button {
                    isRunning ? stop() : start()
                } label: {
                    Text(isRunning ? "중지" : (results.isEmpty ? "평가 세트 실행" : "다시 실행"))
                        .font(.pretendardSemiBold(14))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(isRunning ? Color.gray03 : Color.green03, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(cases.isEmpty || (!isRunning && AppleMealFoodInterpreter.unavailabilityReason != nil))

                Button {
                    UIPasteboard.general.string = reportText()
                    copied = true
                } label: {
                    Text(copied ? "복사했어요" : "전체 복사")
                        .font(.pretendardSemiBold(14))
                        .foregroundStyle(Color.black01)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Color.gray02.opacity(0.5), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(results.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    Text(statusText)
                        .font(.pretendardMedium(12))
                        .foregroundStyle(Color.gray03)
                    ForEach(results.reversed()) { result in
                        Text(summary(result))
                            .font(.pretendardMedium(13))
                            .foregroundStyle(Color.black01)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .background(Color.gray01)
        .preferredColorScheme(.light)
        .onAppear(perform: load)
        .onDisappear(perform: stop)
    }

    private var statusText: String {
        if let loadError { return "평가 세트를 읽지 못했어요: \(loadError)" }
        if let reason = AppleMealFoodInterpreter.unavailabilityReason, !isRunning { return reason }
        let progress = "\(results.count)/\(cases.count)건"
        if isRunning { return "실행 중 \(progress). 화면을 켜 둔 채 기다려 주세요. 식사 기록은 저장하지 않아요." }
        if results.isEmpty { return "평가 세트 \(cases.count)건을 기기 안 AI로 돌려요. 한 건에 수십 초가 걸릴 수 있어요. 식사 기록은 저장하지 않아요." }
        let correct = results.filter { $0.verdict == .correct }.count
        return "\(progress) 완료, 맞음 \(correct)건. 전체 복사로 요약과 항목별 표를 가져가세요."
    }

    private func summary(_ result: MealEvaluationResult) -> String {
        let c = result.evaluationCase
        let foods = result.foods.map { food in
            "\(food.isEstimated ? "(AI 추정)" : food.databaseName) \(Int(food.kcal.rounded()))kcal [\(food.nutritionPath) / \(food.portionPath)]"
        }
        var lines = ["\(c.id) \(c.input) → \(result.verdict.rawValue)"]
        if !foods.isEmpty { lines.append(foods.joined(separator: "\n")) }
        if !result.reasons.isEmpty { lines.append(result.reasons.joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }

    private func load() {
        guard cases.isEmpty else { return }
        do {
            cases = try MealEvaluationSet.load().cases
        } catch {
            loadError = "\(error)"
        }
    }

    private func start() {
        results = []
        copied = false
        startedAt = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        let cases = self.cases
        runTask = Task {
            let catalog = FoodCatalogService()
            for evaluationCase in cases {
                if Task.isCancelled { break }
                let service = AIMealEntryService(catalog: catalog)
                let result = await MealEvaluationRunner.run(evaluationCase, service: service, catalog: catalog,
                                                            placeholderEstimates: false, timeout: .seconds(120))
                if Task.isCancelled { break }
                results.append(result)
            }
            UIApplication.shared.isIdleTimerDisabled = false
            runTask = nil
        }
    }

    private func stop() {
        runTask?.cancel()
        runTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func reportText() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "-")(\(info["CFBundleVersion"] as? String ?? "-"))"
        let started = startedAt.map { $0.formatted(date: .numeric, time: .shortened) } ?? "-"
        let notes = [
            "실행 환경: 실기기 \(UIDevice.current.model) iOS \(UIDevice.current.systemVersion), 기기 안 AI, Debug 빌드 \(version)",
            "실행 시각: \(started), \(results.count)/\(cases.count)건" + (results.count < cases.count ? " (중간에 멈춤)" : ""),
            "질문: 선택지 질문은 첫 선택지를 고르고, 수량 질문(\"얼마나\")과 선택지 없는 질문에서 멈춤(\"질문으로 넘어감\")",
            "판정 순서: 오류 → 질문으로 넘어감 → 항목 다름 → 범위 밖 → 맞음. 식사 기록은 저장하지 않음",
        ]
        return MealEvaluationRunner.report(results, title: "검색 정확도 평가(실기기)", notes: notes)
    }

    private var header: some View {
        ZStack {
            Text("평가 세트 실행")
                .font(.pretendardSemiBold(16))
                .foregroundStyle(Color.black01)

            HStack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.black01)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("뒤로가기")

                Spacer()
            }
            .padding(.leading, 4)
        }
        .frame(height: 56)
    }
}
#endif
