import Foundation
import UIKit

struct SniperConfig: Codable, Equatable {
    var endpoint: String
    var itemId: Int
    var price: Int
    var cookie: String
    var userAgent: String
    var concurrency: Int
    var targetResetEpochMs: Int // Unix timestamp (ms) của lúc reset
    var currency: String = "KRW"
    /// Bắn sớm bao nhiêu ms trước mốc reset để bù độ trễ mạng.
    var preFireMs: Int = 250
}

enum PurchaseStatus: String {
    case success = "SUCCESS"
    case businessFailure = "BIZ_FAIL"
    case httpError = "HTTP_ERROR"
    case networkError = "NETWORK_ERROR"
    case invalidConfig = "INVALID"
    case unexpectedResponse = "BAD_RESPONSE"
    case cancelled = "CANCELLED"
}

struct PurchaseResult {
    let workerId: Int
    let status: PurchaseStatus
    let message: String
    let rawResponse: String?
}

/// Toàn bộ class được cô lập trên main actor vì vừa chạm vào UIKit
/// (`beginBackgroundTask`) vừa cập nhật UI thông qua callback.
@MainActor
final class FCOnlineSniper {
    private let session: URLSession

    private var isSniping = false
    private var runTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    var onResult: ((PurchaseResult) -> Void)?
    var onStatusUpdate: ((String) -> Void)?
    /// Gọi đúng một lần khi một lượt snipe kết thúc. Tham số = có mua được hay không.
    var onFinish: ((Bool) -> Void)?

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 5.0
        configuration.timeoutIntervalForResource = 10.0
        configuration.httpMaximumConnectionsPerHost = 64
        // Sniping cần fail-fast, không nên treo chờ mạng.
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        session = URLSession(configuration: configuration)
    }

    // MARK: - Lifecycle

    func startSniping(config: SniperConfig) {
        guard !isSniping else {
            onStatusUpdate?("Sniper đang chạy rồi.")
            return
        }

        isSniping = true
        onStatusUpdate?("Đang khởi động Sniper...")
        beginBackgroundTask()

        runTask = Task { [weak self] in
            guard let self = self else { return }
            let didWin = await self.performSnipeRoutine(config: config)
            self.onFinish?(didWin)
        }
    }

    func stopSniping() {
        let wasRunning = isSniping
        isSniping = false
        cancelRunTask()
        cancelActiveRequests()
        endBackgroundTask()
        onStatusUpdate?(wasRunning ? "Đã dừng Sniper." : "Sniper chưa chạy.")
    }

    private func cancelRunTask() {
        let task = runTask
        runTask = nil
        task?.cancel()
    }

    private func cancelActiveRequests() {
        session.getAllTasks { tasks in
            tasks.forEach { $0.cancel() }
        }
    }

    // MARK: - Background task

    private func beginBackgroundTask() {
        endBackgroundTask()

        let id = UIApplication.shared.beginBackgroundTask(withName: "FCOnlineSniper") { [weak self] in
            Task { @MainActor in
                self?.handleBackgroundTaskExpiry()
            }
        }

        backgroundTaskID = id
        if id == .invalid {
            onStatusUpdate?("⚠️ Không xin được thời gian chạy nền — hãy giữ app ở foreground.")
        }
    }

    private func endBackgroundTask() {
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        if id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func handleBackgroundTaskExpiry() {
        onStatusUpdate?("⏱️ Hết thời gian chạy nền — dừng sniper.")
        isSniping = false
        endBackgroundTask()
        cancelRunTask()
        cancelActiveRequests()
    }

    // MARK: - Routine

    private func performSnipeRoutine(config: SniperConfig) async -> Bool {
        defer {
            isSniping = false
            runTask = nil
            endBackgroundTask()
        }

        let localNowMs = Date().timeIntervalSince1970 * 1000
        let msUntilTarget = Double(config.targetResetEpochMs) - localNowMs

        var calibration = TimeCalibration(offsetMs: 0, roundTripMs: 0)
        if msUntilTarget > 5_000 {
            onStatusUpdate?("Đang đồng bộ thời gian server...")
            calibration = await calibrateTime(config: config)
            if calibration.didSync {
                onStatusUpdate?(String(
                    format: "Đã đồng bộ giờ server (lệch %.0f ms, RTT %.0f ms).",
                    calibration.offsetMs,
                    calibration.roundTripMs
                ))
            }
        }

        guard isSniping, !Task.isCancelled else { return false }

        let fireAtMs = Double(config.targetResetEpochMs)
            - Double(max(0, config.preFireMs))
            + calibration.offsetMs
        let waitMs = fireAtMs - Date().timeIntervalSince1970 * 1000

        if waitMs > 0 {
            onStatusUpdate?("Chờ \(Self.format(milliseconds: waitMs)) nữa...")

            // Canh mốc theo từng bước nhỏ để không bị trôi và không tràn UInt64
            // khi người dùng chọn mốc thời gian rất xa.
            while isSniping && !Task.isCancelled {
                let remainingMs = fireAtMs - Date().timeIntervalSince1970 * 1000
                if remainingMs <= 0 { break }

                let stepMs: Double
                if remainingMs > 1_000 {
                    stepMs = 1_000
                } else if remainingMs > 100 {
                    stepMs = 20
                } else {
                    stepMs = 3
                }
                try? await Task.sleep(nanoseconds: UInt64(stepMs * 1_000_000))
            }
        } else {
            onStatusUpdate?("Đã qua mốc reset — bắn request ngay!")
        }

        guard isSniping, !Task.isCancelled else { return false }

        onStatusUpdate?("🚀 Đang bắn \(max(1, min(config.concurrency, 100))) request...")
        return await fireRequests(config: config)
    }

    private static func format(milliseconds: Double) -> String {
        guard milliseconds >= 60_000 else {
            return String(format: "%.1f giây", milliseconds / 1000)
        }
        let totalSeconds = Int(milliseconds / 1000)
        return "\(totalSeconds / 60) phút \(totalSeconds % 60) giây"
    }

    // MARK: - Time sync

    private struct TimeCalibration {
        let offsetMs: Double
        let roundTripMs: Double
        var didSync: Bool = false
    }

    private func calibrateTime(config: SniperConfig) async -> TimeCalibration {
        guard let url = URL(string: "https://api.fc.ea.com/v1/time") else {
            return TimeCalibration(offsetMs: 0, roundTripMs: 0)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 3
        if !config.userAgent.isEmpty {
            request.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        }
        if !config.cookie.isEmpty {
            request.setValue(config.cookie, forHTTPHeaderField: "Cookie")
        }

        let start = Date().timeIntervalSince1970 * 1000

        do {
            let (data, response) = try await session.data(for: request)
            let end = Date().timeIntervalSince1970 * 1000

            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                onStatusUpdate?("Không đồng bộ được giờ server — dùng giờ máy.")
                return TimeCalibration(offsetMs: 0, roundTripMs: 0)
            }

            guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let serverTime = Self.epochMilliseconds(from: payload) else {
                onStatusUpdate?("Không đọc được serverTime — dùng giờ máy.")
                return TimeCalibration(offsetMs: 0, roundTripMs: 0)
            }

            let roundTrip = max(end - start, 0)
            let localMidpoint = start + roundTrip / 2
            return TimeCalibration(
                offsetMs: serverTime - localMidpoint,
                roundTripMs: roundTrip,
                didSync: true
            )
        } catch {
            onStatusUpdate?("Lỗi đồng bộ thời gian: \(error.localizedDescription)")
            return TimeCalibration(offsetMs: 0, roundTripMs: 0)
        }
    }

    /// Chấp nhận serverTime dạng giây/ms, kiểu số hoặc chuỗi, và cả JSON lồng trong `data`.
    private static func epochMilliseconds(from payload: [String: Any]) -> Double? {
        var candidates: [Any?] = [payload["serverTime"]]
        if let nested = payload["data"] as? [String: Any] {
            candidates.append(nested["serverTime"])
            candidates.append(nested["timestamp"])
        }
        candidates.append(payload["timestamp"])

        for candidate in candidates {
            guard let candidate = candidate else { continue }

            let raw: Double?
            switch candidate {
            case let value as Double: raw = value
            case let value as Int: raw = Double(value)
            case let value as String: raw = Double(value)
            default: raw = nil
            }
            if let raw = raw, raw > 0 {
                // Nhỏ hơn 1e12 gần như chắc chắn là epoch giây.
                return raw < 1_000_000_000_000 ? raw * 1000 : raw
            }
        }
        return nil
    }

    // MARK: - Requests

    private func fireRequests(config: SniperConfig) async -> Bool {
        let concurrency = max(1, min(config.concurrency, 100))
        var winner: PurchaseResult?

        await withTaskGroup(of: PurchaseResult.self) { group in
            for workerId in 1...concurrency {
                group.addTask { [weak self] in
                    guard let self = self else {
                        return PurchaseResult(
                            workerId: workerId,
                            status: .cancelled,
                            message: "Đã huỷ",
                            rawResponse: nil
                        )
                    }
                    return await self.attemptPurchase(workerId: workerId, config: config)
                }
            }

            for await result in group {
                self.onResult?(result)

                // Chỉ worker thắng đầu tiên được ghi nhận; các request còn lại bị huỷ.
                if result.status == .success, winner == nil {
                    winner = result
                    self.isSniping = false
                    group.cancelAll()
                    self.cancelActiveRequests()
                }
            }
        }

        if let winner = winner {
            onStatusUpdate?("✅ WINNER! Worker #\(winner.workerId) đã mua thành công!")
            return true
        }

        // Người dùng bấm dừng hoặc hết thời gian chạy nền: đừng ghi đè trạng thái "Đã dừng".
        if !isSniping || Task.isCancelled {
            return false
        }

        onStatusUpdate?("❌ Thất bại: không mua được. Xem log để biết lỗi.")
        return false
    }

    private func attemptPurchase(workerId: Int, config: SniperConfig) async -> PurchaseResult {
        guard isSniping, !Task.isCancelled else {
            return PurchaseResult(workerId: workerId, status: .cancelled, message: "Đã dừng", rawResponse: nil)
        }

        guard let url = URL(string: config.endpoint),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return PurchaseResult(
                workerId: workerId,
                status: .invalidConfig,
                message: "Endpoint URL không hợp lệ",
                rawResponse: nil
            )
        }

        let payload = buildPayload(config: config)
        guard JSONSerialization.isValidJSONObject(payload),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return PurchaseResult(
                workerId: workerId,
                status: .invalidConfig,
                message: "Không tạo được JSON payload",
                rawResponse: nil
            )
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !config.userAgent.isEmpty {
            request.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        }
        if !config.cookie.isEmpty {
            request.setValue(config.cookie, forHTTPHeaderField: "Cookie")
        }
        request.setValue("https://fc.online.ea.com", forHTTPHeaderField: "Origin")
        request.setValue("https://fc.online.ea.com/", forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await session.data(for: request)
            let bodyString = String(data: data, encoding: .utf8)

            guard let http = response as? HTTPURLResponse else {
                return PurchaseResult(
                    workerId: workerId,
                    status: .unexpectedResponse,
                    message: "Response không hợp lệ",
                    rawResponse: bodyString
                )
            }

            guard (200..<300).contains(http.statusCode) else {
                return PurchaseResult(
                    workerId: workerId,
                    status: .httpError,
                    message: "HTTP \(http.statusCode)",
                    rawResponse: bodyString
                )
            }

            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return PurchaseResult(
                    workerId: workerId,
                    status: .unexpectedResponse,
                    message: "Response không phải JSON",
                    rawResponse: bodyString
                )
            }

            let code = json["code"] as? Int
            let success = json["success"] as? Bool
            if success == true || code == 0 {
                return PurchaseResult(
                    workerId: workerId,
                    status: .success,
                    message: "Mua thành công!",
                    rawResponse: bodyString
                )
            }

            let message = (json["message"] as? String)
                ?? (json["errorMessage"] as? String)
                ?? "Lỗi nghiệp vụ không xác định"
            return PurchaseResult(
                workerId: workerId,
                status: .businessFailure,
                message: message,
                rawResponse: bodyString
            )
        } catch is CancellationError {
            return PurchaseResult(workerId: workerId, status: .cancelled, message: "Đã huỷ", rawResponse: nil)
        } catch let error as URLError where error.code == .cancelled {
            return PurchaseResult(workerId: workerId, status: .cancelled, message: "Đã huỷ", rawResponse: nil)
        } catch {
            return PurchaseResult(
                workerId: workerId,
                status: .networkError,
                message: error.localizedDescription,
                rawResponse: nil
            )
        }
    }

    private func buildPayload(config: SniperConfig) -> [String: Any] {
        let timestamp = Int(Date().timeIntervalSince1970 * 1000)
        let nonce = Int.random(in: 100_000...999_999)
        return [
            "itemId": config.itemId,
            "price": config.price,
            "currency": config.currency,
            "timestamp": timestamp,
            "nonce": nonce
        ]
    }
}
