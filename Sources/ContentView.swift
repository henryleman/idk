import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = SniperViewModel()
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case endpoint
        case itemId
        case price
        case cookie
        case userAgent
    }

    var body: some View {
        NavigationStack {
            Form {
                apiSection
                scheduleSection
                controlSection
                statusSection
                logSection
            }
            .navigationTitle("FC Online Sniper")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar { keyboardToolbar }
        }
    }

    // MARK: - Cấu hình API

    private var apiSection: some View {
        Section {
            TextField("Endpoint URL", text: $viewModel.config.endpoint)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .endpoint)

            LabeledContent("Item ID") {
                TextField("12345678", text: $viewModel.config.itemIdStr)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .itemId)
            }

            LabeledContent("Giá") {
                TextField("150000", text: $viewModel.config.priceStr)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .price)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Cookie")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("session=...", text: $viewModel.config.cookie, axis: .vertical)
                    .lineLimit(1...4)
                    .font(.footnote.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .cookie)
            }

            LabeledContent("User Agent") {
                TextField("FCOnline/1.0", text: $viewModel.config.userAgent)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .userAgent)
            }

            Stepper(value: $viewModel.config.concurrency, in: 1...50) {
                HStack {
                    Text("Concurrency")
                    Spacer()
                    Text("\(viewModel.config.concurrency)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Stepper(value: $viewModel.config.preFireMs, in: 0...2000, step: 50) {
                HStack {
                    Text("Bắn sớm")
                    Spacer()
                    Text("\(viewModel.config.preFireMs) ms")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Cấu hình API")
        }
    }

    // MARK: - Thời gian reset

    private var scheduleSection: some View {
        Section {
            DatePicker("Thời điểm reset", selection: $viewModel.targetDate)

            HStack {
                Text("Còn lại")
                Spacer()
                TimelineView(.periodic(from: .now, by: 0.1)) { context in
                    let remaining = viewModel.targetDate.timeIntervalSince(context.date)
                    Text(Self.countdownText(remaining: remaining))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(remaining > 0 ? Color.primary : Color.red)
                }
            }

            HStack(spacing: 12) {
                Button("+5 phút") { viewModel.bumpTarget(minutes: 5) }
                Button("+30 phút") { viewModel.bumpTarget(minutes: 30) }
                Button("+1 giờ") { viewModel.bumpTarget(minutes: 60) }
            }
            .buttonStyle(.bordered)
            .font(.footnote)
        } header: {
            Text("Thời gian reset")
        } footer: {
            if viewModel.targetDate <= Date() {
                Text("Mốc thời gian đã qua — request sẽ được bắn ngay khi bắt đầu.")
                    .foregroundStyle(.red)
            } else {
                Text("Giờ được đồng bộ với server trước khi bắn.")
            }
        }
    }

    // MARK: - Điều khiển

    private var controlSection: some View {
        Section {
            HStack(spacing: 12) {
                Button {
                    viewModel.startSniping()
                } label: {
                    Label(viewModel.isRunning ? "Đang chạy..." : "Bắt đầu", systemImage: "bolt.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(viewModel.isRunning)

                Button(role: .destructive) {
                    viewModel.stopSniping()
                } label: {
                    Label("Dừng", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!viewModel.isRunning)
            }
            .controlSize(.large)
        }
    }

    // MARK: - Trạng thái

    private var statusSection: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(viewModel.isRunning ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 10, height: 10)
                    .padding(.top, 5)

                Text(viewModel.status)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Trạng thái")
        }
    }

    // MARK: - Log kết quả

    private var logSection: some View {
        Section {
            if viewModel.log.isEmpty {
                Text("Chưa có kết quả nào.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.log) { entry in
                    logRow(entry)
                }
            }
        } header: {
            HStack {
                Text("Kết quả (\(viewModel.log.count))")
                Spacer()
                if !viewModel.log.isEmpty {
                    Button("Xoá") { viewModel.clearLog() }
                        .font(.caption)
                        .textCase(nil)
                }
            }
        }
    }

    private func logRow(_ entry: LogEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("#\(entry.workerId)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.status.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(entry.status.tint)
                Text(entry.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Text(entry.date, style: .time)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Helpers

    @ToolbarContentBuilder
    private var keyboardToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Xong") { focusedField = nil }
        }
    }

    private static func countdownText(remaining: TimeInterval) -> String {
        guard remaining > 0 else { return "Đã đến giờ" }

        let totalTenths = Int((remaining * 10).rounded(.down))
        let totalSeconds = totalTenths / 10
        let tenths = totalTenths % 10
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d.%d", minutes, seconds, tenths)
    }
}

// MARK: - ViewModel

@MainActor
final class SniperViewModel: ObservableObject {
    @Published var config: ConfigModel {
        didSet { schedulePersist() }
    }
    @Published var targetDate: Date {
        didSet { schedulePersist() }
    }
    @Published private(set) var status: String = "Sẵn sàng."
    @Published private(set) var isRunning = false
    @Published private(set) var log: [LogEntry] = []

    private let sniper = FCOnlineSniper()
    private var persistWorkItem: DispatchWorkItem?

    init() {
        var storedConfig = ConfigStore.loadConfig() ?? .default
        storedConfig.concurrency = min(max(storedConfig.concurrency, 1), 50)
        storedConfig.preFireMs = min(max(storedConfig.preFireMs, 0), 2000)

        self.config = storedConfig
        self.targetDate = ConfigStore.loadTargetDate() ?? Date().addingTimeInterval(3600)

        sniper.onStatusUpdate = { [weak self] message in
            Task { @MainActor in
                self?.status = message
            }
        }

        sniper.onResult = { [weak self] result in
            Task { @MainActor in
                self?.append(result)
            }
        }

        sniper.onFinish = { [weak self] didWin in
            Task { @MainActor in
                self?.finish(didWin: didWin)
            }
        }
    }

    // MARK: - Actions

    func startSniping() {
        guard !isRunning else { return }

        let endpoint = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: endpoint),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            fail("Lỗi: Endpoint URL không hợp lệ.")
            return
        }

        let itemIdText = config.itemIdStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let itemId = Int(itemIdText), itemId > 0 else {
            fail("Lỗi: Item ID phải là số nguyên dương.")
            return
        }

        let priceText = config.priceStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let price = Int(priceText), price > 0 else {
            fail("Lỗi: Giá phải là số nguyên dương.")
            return
        }

        let sniperConfig = SniperConfig(
            endpoint: endpoint,
            itemId: itemId,
            price: price,
            cookie: config.cookie.trimmingCharacters(in: .whitespacesAndNewlines),
            userAgent: config.userAgent.trimmingCharacters(in: .whitespacesAndNewlines),
            concurrency: config.concurrency,
            targetResetEpochMs: Int((targetDate.timeIntervalSince1970 * 1000).rounded()),
            currency: "KRW",
            preFireMs: config.preFireMs
        )

        log.removeAll(keepingCapacity: true)
        isRunning = true
        status = "Đang chuẩn bị..."
        sniper.startSniping(config: sniperConfig)
    }

    func stopSniping() {
        sniper.stopSniping()
        isRunning = false
    }

    func bumpTarget(minutes: Int) {
        targetDate = targetDate.addingTimeInterval(TimeInterval(minutes * 60))
    }

    func clearLog() {
        log.removeAll()
    }

    // MARK: - Results

    private func append(_ result: PurchaseResult) {
        log.insert(
            LogEntry(
                date: Date(),
                workerId: result.workerId,
                status: result.status,
                message: result.message
            ),
            at: 0
        )

        // Giữ log có giới hạn để không phình bộ nhớ khi concurrency cao.
        if log.count > 200 {
            log.removeLast(log.count - 200)
        }
    }

    private func finish(didWin: Bool) {
        isRunning = false
        if didWin {
            triggerHaptic(.success)
        }
    }

    private func fail(_ message: String) {
        status = message
        triggerHaptic(.error)
    }

    // MARK: - Persistence

    private func schedulePersist() {
        persistWorkItem?.cancel()

        let configSnapshot = config
        let targetSnapshot = targetDate
        let workItem = DispatchWorkItem {
            ConfigStore.saveConfig(configSnapshot)
            ConfigStore.saveTargetDate(targetSnapshot)
        }
        persistWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: workItem)
    }
}

// MARK: - Log entry

struct LogEntry: Identifiable {
    let id = UUID()
    let date: Date
    let workerId: Int
    let status: PurchaseStatus
    let message: String
}

extension PurchaseStatus {
    var displayName: String {
        switch self {
        case .success: return "THÀNH CÔNG"
        case .businessFailure: return "LỖI NGHIỆP VỤ"
        case .httpError: return "LỖI HTTP"
        case .networkError: return "LỖI MẠNG"
        case .invalidConfig: return "CẤU HÌNH SAI"
        case .unexpectedResponse: return "PHẢN HỒI LẠ"
        case .cancelled: return "ĐÃ HUỶ"
        }
    }

    var tint: Color {
        switch self {
        case .success: return .green
        case .businessFailure: return .orange
        case .httpError, .networkError: return .red
        case .invalidConfig, .unexpectedResponse: return .orange
        case .cancelled: return .secondary
        }
    }
}

#Preview {
    ContentView()
}
