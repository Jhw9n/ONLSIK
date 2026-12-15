import Foundation
import Observation

@Observable
final class MealEntryViewModel {
    struct InputRow: Identifiable {
        let id: UUID = UUID()
        var text: String = ""
    }

    enum Phase {
        case idle
        case analyzing
        case question(MealEntryQuestion)
        case ready
        case failed(String)
    }

    private(set) var inputRows: [InputRow] = [InputRow()]
    private(set) var activeRowID: UUID?
    private(set) var failedRowID: UUID?
    private(set) var showsSplitHint = false
    private var rowResults: [UUID: [MealEntryItem]] = [:]
    var text: String { inputRows.map(\.text).joined(separator: "\n") }
    var mealType: MealType
    private(set) var phase: Phase = .idle
    private(set) var items: [MealEntryItem] = []
    private(set) var invalidQuantityIDs: Set<UUID> = []
    private(set) var recentMeals: [RecentMealEntry] = []
    private(set) var recentMealsFailed = false
    private(set) var isSaving = false
    var saveError: String?
    /// 가까운 음식 고르기의 "직접 검색하기"를 눌렀을 때 화면이 검색을 고르기 모드로 연다(#63 4b).
    private(set) var directSearchRequest: DirectSearchRequest?

    struct DirectSearchRequest: Identifiable {
        let id = UUID()
        let choice: MealEntryChoice
        /// 검색어(입력한 음식 이름)
        var query: String { choice.closeFood?.searchInput?.name ?? "" }
    }

    @ObservationIgnored private let analyzer: any MealEntryAnalyzing
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var requestID: UUID?
    @ObservationIgnored private var retryChoice: MealEntryChoice?
    @ObservationIgnored private let analysisTimeout: Duration
    /// 검색 개선 기록(#51). 화면에서 일어난 일을 덧붙이기만 하고 분석·저장에는 관여하지 않는다.
    @ObservationIgnored private let searchLog: SearchImprovementLog
    /// 보여 준 질문의 기록(사용자가 고르면 최종 행동과 함께 남긴다)
    @ObservationIgnored private var pendingSearchLog: SearchImprovementEntry?
    @ObservationIgnored private var pendingIsKindQuestion = false

    init(mealType: MealType, analyzer: (any MealEntryAnalyzing)? = nil, analysisTimeout: Duration = .seconds(60),
         searchLog: SearchImprovementLog? = nil) {
        self.mealType = mealType
        self.analyzer = analyzer ?? AIMealEntryService()
        self.analysisTimeout = analysisTimeout
        self.searchLog = searchLog ?? .shared
    }

    var canSubmit: Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isSaving else { return false }
        if case .analyzing = phase { return false }
        return true
    }

    var canSave: Bool {
        guard case .ready = phase else { return false }
        return !isSaving && !items.isEmpty && invalidQuantityIDs.isEmpty && items.allSatisfy(\.isValid)
    }

    var totalCalories: Double { items.reduce(0) { $0 + $1.nutrition.calories } }
    /// 화면 합계. 음식별로 보이는 반올림 값의 합이라 카드 숫자를 더한 값과 항상 같다.
    var displayedTotalCalories: Int { items.reduce(0) { $0 + $1.displayedCalories } }

    static func calorieText(_ calories: Int) -> String {
        "약 \(calories.formatted(.number.grouping(.automatic))) kcal"
    }
    var canAddRow: Bool { inputRows.count < 8 && !isSaving }

    func isRowComplete(_ id: UUID) -> Bool { rowResults[id] != nil }

    @discardableResult
    func addRow(after id: UUID? = nil) -> UUID? {
        guard !isSaving else { return nil }
        let index = id.flatMap { rowID in inputRows.firstIndex { $0.id == rowID } } ?? (inputRows.count - 1)
        if inputRows[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return inputRows[index].id
        }
        if inputRows.indices.contains(index + 1), inputRows[index + 1].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return inputRows[index + 1].id
        }
        guard canAddRow else { return nil }
        let row = InputRow()
        inputRows.insert(row, at: index + 1)
        return row.id
    }

    @discardableResult
    func updateRow(_ id: UUID, text value: String) -> UUID? {
        guard !isSaving, let index = inputRows.firstIndex(where: { $0.id == id }), inputRows[index].text != value else { return nil }
        let lines = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        guard inputRows.count + lines.count - 1 <= 8 else {
            saveError = "한 번에 8줄까지 입력할 수 있어요. 나누어 붙여넣어주세요."
            return nil
        }
        cancelAnalysis()
        rowResults.removeValue(forKey: id)
        inputRows[index].text = lines[0]
        let added = lines.dropFirst().map { InputRow(text: $0) }
        inputRows.insert(contentsOf: added, at: index + 1)
        resetAfterEditing()
        return added.last?.id
    }

    @discardableResult
    func removeRow(_ id: UUID) -> UUID? {
        guard !isSaving, let index = inputRows.firstIndex(where: { $0.id == id }) else { return nil }
        cancelAnalysis()
        rowResults.removeValue(forKey: id)
        inputRows.remove(at: index)
        if inputRows.isEmpty { inputRows = [InputRow()] }
        resetAfterEditing()
        return inputRows[min(index, inputRows.count - 1)].id
    }

    private func refreshItems() {
        items = inputRows.flatMap { rowResults[$0.id] ?? [] }
        invalidQuantityIDs.formIntersection(Set(items.map(\.id)))
    }

    private func resetAfterEditing() {
        failedRowID = nil
        activeRowID = nil
        showsSplitHint = false
        saveError = nil
        refreshItems()
        let filled = inputRows.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        phase = !filled.isEmpty && filled.allSatisfy { rowResults[$0.id] != nil } && !items.isEmpty ? .ready : .idle
    }

    func updateText(_ value: String) {
        guard text != value else { return }
        cancelAnalysis()
        inputRows = value.components(separatedBy: "\n").map { InputRow(text: $0) }
        rowResults = [:]
        resetAfterEditing()
    }

    func submit() {
        guard canSubmit else { return }
        beginAnalysis(choice: nil)
    }

    func retry() {
        guard case .failed = phase else { return }
        beginAnalysis(choice: retryChoice)
    }

    private func beginAnalysis(choice: MealEntryChoice?) {
        let choiceRowID = activeRowID
        cancelAnalysis()
        failedRowID = nil
        showsSplitHint = false
        guard text.count <= 500, inputRows.count <= 8 else {
            phase = .failed(MealEntryError.inputTooLong.localizedDescription)
            return
        }
        let currentID = UUID()
        let pendingRows = inputRows.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && rowResults[$0.id] == nil }
        requestID = currentID
        retryChoice = choice
        phase = .analyzing
        saveError = nil
        timeoutTask = Task { [weak self, analysisTimeout] in
            do { try await Task.sleep(for: analysisTimeout) } catch { return }
            guard let self, self.requestID == currentID else { return }
            MealDebugLog.log("오류: 화면 시간 초과 timedOut")
            self.analysisTask?.cancel()
            self.analysisTask = nil
            self.requestID = nil
            self.failedRowID = self.activeRowID
            self.phase = .failed(MealEntryError.timedOut.localizedDescription)
        }
        analysisTask = Task { [weak self, analyzer] in
            do {
                for row in pendingRows {
                    try Task.checkCancellation()
                    guard let self, self.requestID == currentID else { return }
                    self.activeRowID = row.id
                    let rowText = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let result: MealEntryAnalysis
                    let isFreshAnalysis: Bool
                    if let choice, row.id == choiceRowID {
                        result = try await analyzer.resolve(choice)
                        isFreshAnalysis = false
                    } else {
                        self.retryChoice = nil
                        self.flushPendingSearchLog()
                        result = try await analyzer.analyze(rowText)
                        isFreshAnalysis = true
                    }
                    try Task.checkCancellation()
                    guard self.requestID == currentID else { return }
                    switch result {
                    case .question(let question):
                        guard !question.choices.isEmpty || question.clarification != nil,
                              Set(question.choices.map(\.id)).count == question.choices.count
                        else {
                            MealDebugLog.log("오류: 화면 질문 검증 invalidResult(선택지 없음 또는 중복)")
                            throw MealEntryError.invalidResult
                        }
                        self.phase = .question(question)
                        self.retryChoice = nil
                        self.recordQuestion(question, inputText: rowText)
                        self.finishAnalysis()
                        return
                    case .ready(let resultItems):
                        try self.validate(resultItems)
                        let existingIDs = Set(self.items.map(\.id))
                        guard resultItems.allSatisfy({ !existingIDs.contains($0.id) }) else {
                            MealDebugLog.log("오류: 화면 기록 검증 invalidResult(이미 있는 기록과 중복)")
                            throw MealEntryError.invalidResult
                        }
                        self.rowResults[row.id] = resultItems
                        self.refreshItems()
                        if isFreshAnalysis { self.recordAutomatic(resultItems, inputText: rowText) }
                    }
                }
                guard let self, self.requestID == currentID else { return }
                try self.validate(self.items)
                self.phase = .ready
                self.activeRowID = nil
                self.retryChoice = nil
                self.finishAnalysis()
            } catch {
                guard let self, self.requestID == currentID, !Task.isCancelled else { return }
                let failure = error as? MealEntryError ?? .generationFailed
                self.failedRowID = self.activeRowID
                self.recordFailure(failure)
                switch failure {
                case .foodNotFound, .invalidResult, .generationFailed: self.showsSplitHint = true
                default: self.showsSplitHint = false
                }
                self.phase = .failed(failure.localizedDescription)
                self.finishAnalysis()
            }
        }
    }

    func select(_ choice: MealEntryChoice) {
        guard case .question(let question) = phase,
              let currentChoice = question.choices.first(where: { $0.id == choice.id }) else { return }
        if currentChoice.closeFood?.kind == .directSearch {
            // 검색에서 고른 뒤에 기록한다(finishDirectSearch). 고르지 않고 돌아오면 이 질문이 그대로 남는다.
            directSearchRequest = DirectSearchRequest(choice: currentChoice)
            return
        }
        recordSelection(currentChoice, in: question)
        beginAnalysis(choice: currentChoice)
    }

    /// 직접 검색(고르기 모드)에서 돌아왔을 때(#63 4b). 고른 음식은 저장하지 않고, 입력한 양과 다른 줄을 그대로 둔 채
    /// MealFoodSelection(input:food:)로 분석을 이어 간다. 고르지 않고 나오면 선택 화면으로 돌아온다.
    func finishDirectSearch(_ request: DirectSearchRequest, picked food: FoodCatalogItem?) {
        guard directSearchRequest?.id == request.id else { return }
        directSearchRequest = nil
        guard let food, let input = request.choice.closeFood?.searchInput,
              case .question(let question) = phase, question.choices.contains(where: { $0.id == request.choice.id }) else { return }
        // 직접 고른 음식이라 제품이어도 제품 확인 질문을 다시 내지 않는다.
        let choice = MealEntryChoice(id: "direct-search-\(food.id)", title: food.recordedName, items: request.choice.items,
            selection: MealFoodSelection(input: input, food: food, isProductConfirmed: true), remainingFoods: request.choice.remainingFoods)
        recordSelection(choice, in: question, directSearch: true)
        beginAnalysis(choice: choice)
    }

    func answer(_ details: String) {
        let details = details.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !details.isEmpty, details.count <= 200,
              case .question(let question) = phase,
              var choice = question.clarification,
              var input = choice.continuationInput else { return }
        input.details = details
        choice.continuationInput = input
        flushPendingSearchLog(action: .typedDetails)
        beginAnalysis(choice: choice)
    }

    func selectRecent(_ meal: RecentMealEntry) {
        cancelAnalysis()
        inputRows = [InputRow()]
        rowResults = [:]
        items = []
        invalidQuantityIDs = []
        failedRowID = nil
        activeRowID = nil
        showsSplitHint = false
        do {
            try validate(meal.items)
            guard meal.items.count <= 8 else { throw MealEntryError.inputTooLong }
            inputRows = meal.items.map { InputRow(text: "\($0.food.name) \($0.amountDescription)") }
            for (row, item) in zip(inputRows, meal.items) {
                rowResults[row.id] = [item]
            }
            refreshItems()
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func setQuantity(_ quantity: Double?, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items[index]
        let divisor = item.servingCount * (item.usesWeight ? item.food.baseAmount : 1)
        guard let quantity, quantity.isFinite, (0.1...10000).contains(quantity), divisor > 0 else {
            invalidQuantityIDs.insert(id)
            return
        }
        var updated = item
        updated.scale = quantity / divisor
        guard updated.isValid else {
            invalidQuantityIDs.insert(id)
            return
        }
        items[index] = updated
        for row in inputRows {
            if let itemIndex = rowResults[row.id]?.firstIndex(where: { $0.id == id }) {
                rowResults[row.id]?[itemIndex] = updated
            }
        }
        invalidQuantityIDs.remove(id)
    }

    func remove(_ id: UUID) {
        for row in inputRows {
            rowResults[row.id]?.removeAll { $0.id == id }
        }
        items.removeAll { $0.id == id }
        invalidQuantityIDs.remove(id)
        if items.isEmpty { phase = .idle }
    }

    func loadRecentMeals(store: MealRecordStore, userID: Int64, date: Date) {
        let calendar = Calendar.current
        guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)),
              let start = calendar.date(byAdding: .day, value: -30, to: end) else { return }
        do {
            recentMeals = RecentMealEntry.grouped(from: try store.records(for: userID, from: start, to: end))
            recentMealsFailed = false
        } catch {
            recentMeals = []
            recentMealsFailed = true
        }
    }

    func save(store: MealRecordStore, userID: Int64, date: Date) -> Bool {
        guard canSave else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            try store.insertMeal(items: items, mealType: mealType, recordedAt: date, kakaoUserID: userID)
            items = []
            rowResults = [:]
            phase = .idle
            return true
        } catch {
            saveError = "식사를 저장하지 못했어요. 다시 시도해주세요."
            return false
        }
    }

    func cancelAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        requestID = nil
        retryChoice = nil
        if case .analyzing = phase { phase = .idle }
    }

    private func finishAnalysis() {
        timeoutTask?.cancel()
        timeoutTask = nil
        analysisTask = nil
        requestID = nil
    }

    private func validate(_ result: [MealEntryItem]) throws {
        guard !result.isEmpty, result.allSatisfy(\.isValid), Set(result.map(\.id)).count == result.count else {
            MealDebugLog.log("오류: 화면 기록 검증 invalidResult(빈 기록, 잘못된 값 또는 중복)")
            throw MealEntryError.invalidResult
        }
    }

    // MARK: - 검색 개선 기록(#51)

    /// 질문을 보여 줄 때: 비슷한 음식(b)·열량 확인(e)이면 경우를 붙여 두고, 사용자가 고를 때 최종 행동과 함께 남긴다.
    private func recordQuestion(_ question: MealEntryQuestion, inputText: String) {
        flushPendingSearchLog()
        var reasons: [SearchImprovementEntry.Reason] = []
        if question.isCloseFoodQuestion {
            // 가까운 음식 고르기(#63 4b): 추천이 있으면 b, DB 후보가 없어 추천 없이 나오면 a
            reasons.append(question.choices.first?.closeFood?.badge != nil ? .similarQuestion : .notFound)
        }
        if question.title.contains("열량이 높게") { reasons.append(.calorieCheck) }
        let first = question.choices.first.map(Self.describe)
        pendingSearchLog = SearchImprovementEntry(
            date: .now, inputText: inputText,
            foodName: question.choices.first?.selection?.input.name ?? question.choices.first?.closeFood?.searchInput?.name
                ?? question.clarification?.continuationInput?.name
                ?? Self.largeItems(question.choices.first)?.map(\.food.name).joined(separator: ", ") ?? inputText,
            reasons: reasons, suggestedName: first?.name, suggestedKcal: first?.kcal, suggestedKcalBasis: first?.basis,
            action: .noResponse)
        pendingIsKindQuestion = KindQuestionCatalog.entries.contains { $0.title == question.title }
    }

    /// 질문에서 고를 때: 첫 선택지면 수락, 그 밖은 다른 항목(d).
    /// 가까운 음식 고르기(#63 4b): 추천 칸 → 수락, 다른 음식 칸 → 다른 항목+d, 종류 기준 추정 → 종류 기준 추정(추천이 있었으면 d),
    /// 직접 검색에서 고름 → 직접 검색+d(검색에서 고른 음식 이름·kcal).
    private func recordSelection(_ choice: MealEntryChoice, in question: MealEntryQuestion, directSearch: Bool = false) {
        guard var entry = pendingSearchLog else { return }
        pendingSearchLog = nil
        let index = question.choices.firstIndex { $0.id == choice.id } ?? 0
        let hasRecommendation = question.choices.first?.closeFood?.badge != nil
        if directSearch {
            entry.action = .directSearch
            entry.reasons.append(.userChangedChoice)
        } else if let tile = choice.closeFood, tile.isEstimate {
            // 종류 기준 추정과 끝말 묶음 추정(#71)은 같은 행동(대략 추정을 고름)으로 남기고, 경우는 f·g로 나눈다(#83).
            // 추천 없는 화면에서 붙은 a(영양정보 못 찾음)는 모델 영양 추정이 아니므로 f·g로 바꾼다.
            entry.action = .categoryEstimate
            entry.reasons.removeAll { $0 == .notFound }
            entry.reasons.append(tile.kind.isSuffixEstimate ? .suffixEstimate : .categoryEstimate)
            if hasRecommendation { entry.reasons.append(.userChangedChoice) }
        } else if index == 0 {
            entry.action = .accepted
        } else if pendingIsKindQuestion {
            // 종류 질문(#59)은 제안이 아니라 고르는 질문이라 둘째 선택지를 골라도 d가 아니다(#61).
            entry.action = .otherItem
        } else {
            entry.action = .otherItem
            entry.reasons.append(.userChangedChoice)
        }
        let selected = Self.describe(choice)
        entry.selectedName = selected.name
        entry.selectedKcal = selected.kcal
        entry.selectedKcalBasis = selected.basis
        guard !entry.reasons.isEmpty else { return }
        searchLog.append(entry)
    }

    /// 보여 준 질문에 답하지 않고 넘어갔을 때(새 입력 분석, 화면 닫기). 경우가 붙은 질문만 남긴다.
    func flushPendingSearchLog(action: SearchImprovementEntry.Action = .noResponse) {
        guard var entry = pendingSearchLog else { return }
        pendingSearchLog = nil
        entry.action = action
        guard !entry.reasons.isEmpty else { return }
        searchLog.append(entry)
    }

    /// 질문 없이 기록된 줄: AI 영양 추정이면 a, 입력 이름과 고른 DB 항목 이름이 정규화 뒤에도 다르면 c.
    /// 이름이 다르게 기록되면 저장 출처가 "{출처} · {DB 이름} 영양값 기준"이라 거기서 DB 이름을 읽는다(DB를 다시 조회하지 않음).
    /// 기록 여부는 분석·저장 결과에 영향을 주지 않는다.
    private func recordAutomatic(_ items: [MealEntryItem], inputText: String) {
        for item in items {
            var reasons: [SearchImprovementEntry.Reason] = []
            if item.nutritionBasis == .estimated { reasons.append(.notFound) }
            let databaseName = Self.databaseName(fromSource: item.food.source)
            if item.nutritionBasis != .estimated, let databaseName,
               FoodReferenceCatalog.normalized(databaseName) != FoodReferenceCatalog.normalized(item.food.name),
               !Self.isIntentionalLink(item, databaseName: databaseName) {
                reasons.append(.nameMismatch)
            }
            guard !reasons.isEmpty else { continue }
            let kcal = item.nutrition.calories
            let basis = Self.recordedBasis(item)
            searchLog.append(SearchImprovementEntry(
                date: .now, inputText: inputText, foodName: item.food.name, reasons: reasons,
                suggestedName: item.nutritionBasis == .estimated ? "AI 영양 추정" : (databaseName ?? item.food.name), suggestedKcal: kcal,
                suggestedKcalBasis: basis, selectedName: item.food.name, selectedKcal: kcal, selectedKcalBasis: basis,
                action: .automatic))
        }
    }

    /// "{출처} · {DB 이름} 영양값 기준" 형식의 저장 출처에서 DB 이름(업체 제품이면 "업체명 제품명")
    static func databaseName(fromSource source: String) -> String? {
        let suffix = " 영양값 기준"
        guard source.hasSuffix(suffix), let separator = source.range(of: " · ", options: .backwards) else { return nil }
        let name = source[separator.upperBound..<source.index(source.endIndex, offsetBy: -suffix.count)]
        return name.isEmpty ? nil : String(name)
    }

    /// 영양정보를 찾지 못해 기록하지 못했을 때(a)
    private func recordFailure(_ failure: MealEntryError) {
        guard case .foodNotFound(let name) = failure else { return }
        let inputText = inputRows.first { $0.id == activeRowID }?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? text
        searchLog.append(SearchImprovementEntry(date: .now, inputText: inputText, foodName: name, reasons: [.notFound],
                                                action: .failed))
    }

    /// 일부러 이은 자료라 이름이 달라도 c가 아닌 경우(#61): 참고표 항목(별칭·대표 연결·지정 자료·업체 제품 참고표),
    /// 같은 이름 제품의 가운데 값(업체명만 붙은 같은 이름), 분류어가 붙은 같은 이름(예: 국밥 순대국밥).
    /// 종류 질문은 질문을 거쳐 이 자동 기록 경로로 오지 않는다.
    static func isIntentionalLink(_ item: MealEntryItem, databaseName: String) -> Bool {
        if FoodReferenceCatalog.entry(for: item.food.name) != nil { return true }
        let name = FoodReferenceCatalog.normalized(item.food.name), database = FoodReferenceCatalog.normalized(databaseName)
        if item.productNote != nil, database.hasSuffix(name) || databaseName.contains(" 평균") { return true }
        return AIMealEntryService.isCategoryPrefixedName(databaseName, of: item.food.name)
    }

    /// 기록된 kcal의 기준: "기록 분량 1개"처럼 카드 분량
    private static func recordedBasis(_ item: MealEntryItem) -> String {
        "기록 분량 \(item.amountDescription)"
    }

    /// 열량 확인 선택지처럼 선택이 없는 선택지가 다루는 큰 항목들(1,000kcal 넘는 항목)
    private static func largeItems(_ choice: MealEntryChoice?) -> [MealEntryItem]? {
        guard let choice, choice.selection == nil, choice.closeFood == nil else { return nil }
        let large = choice.items.filter { $0.nutrition.calories > AIMealEntryService.lineCalorieConfirmationLimit }
        return large.isEmpty ? nil : large
    }

    /// 선택지가 가리키는 음식의 이름·kcal·kcal 기준(#61). 선택지의 items는 같은 문장에서 앞서 기록한 다른 음식이라
    /// 먼저 선택(DB 자료, 기준량당 kcal)을 보고, 열량 확인 선택지면 큰 항목(기록 분량 kcal)을 본다.
    static func describe(_ choice: MealEntryChoice) -> (name: String, kcal: Double?, basis: String?) {
        if let tile = choice.closeFood {
            // 가까운 음식 칸(#63 4b): 칸에 보인 kcal(기록 분량) 또는 1인분 기준. 종류 기준 추정은 칸 제목(예: 밥류 기준 추정)
            if tile.kind == .directSearch { return (choice.title, nil, nil) }
            if let item = tile.preparedItem { return (choice.title, item.nutrition.calories, recordedBasis(item)) }
        }
        if let food = choice.selection?.food, !CategoryEstimateCatalog.isCategoryFood(food) {
            let amount = food.baseAmount.formatted(.number.precision(.fractionLength(0...1)))
            return (food.recordedName, food.nutrition.calories, "\(amount)\(food.amountUnit)당")
        }
        if let food = choice.selection?.food {
            let amount = food.baseAmount.formatted(.number.precision(.fractionLength(0...1)))
            return (choice.title, food.nutrition.calories, "\(amount)\(food.amountUnit)당")
        }
        if let large = largeItems(choice) {
            let names = large.map(\.food.name).joined(separator: ", ")
            let amounts = large.map(\.amountDescription).joined(separator: ", ")
            return (names, large.reduce(0) { $0 + $1.nutrition.calories }, "기록 분량 \(amounts)")
        }
        return (choice.title, nil, nil)
    }

    #if DEBUG
    func configurePreview(text: String, phase: Phase, recentMeals: [RecentMealEntry], items: [MealEntryItem] = []) {
        inputRows = text.components(separatedBy: "\n").map { InputRow(text: $0) }
        self.phase = phase
        self.recentMeals = recentMeals
        self.items = []
        rowResults = [:]
        if case .ready = phase {
            rowResults[inputRows[0].id] = items
            refreshItems()
        }
        if case .question = phase { activeRowID = inputRows[0].id }
        if case .failed = phase { failedRowID = inputRows[0].id }
    }
    #endif
}
