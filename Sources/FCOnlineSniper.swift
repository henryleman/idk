import Foundation
import UIKit

struct SniperConfig: Codable {
    var endpoint: String
    var itemId: Int
    var price: Int
    var cookie: String
    var userAgent: String
    var concurrency: Int
    var targetResetEpochMs: Int // Unix timestamp (ms) của lúc reset
    var currency: String = "KRW"
}

struct PurchaseResult {
    let workerId: Int
    let status: String
    let message: String
    let rawResponse: String?
}

class FCOnlineSniper {
    private let session: URLSession
    private var isSniping = false
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    var onResult: ((PurchaseResult) -> Void)?
    var onStatusUpdate: ((String) -> Void)?

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 5.0
        config.timeoutIntervalForResource = 10.0
        config.httpMaximumConnectionsPerHost = 64
        config.waitsForConnectivity = true
        session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func startSniping(config: SniperConfig) {
        isSniping = true
        onStatusUpdate?("Đang khởi động Sniper...")

        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "FCOnlineSniper") { [weak self] in
            self?.endBackgroundTask()
        }

        Task {
            await performSnipeRoutine(config: config)
        }
    }

    func stopSniping() {
        isSniping = false
        endBackgroundTask()
        onStatusUpdate?("Đã dừng Sniper.")
    }

    private func endBackgroundTask() {
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    private func performSnipeRoutine(config: SniperConfig) async {
        onStatusUpdate?("Đang đồng bộ hóa thời gian server...")
        let offset = await calibrateTime(config: config)
        onStatusUpdate?("Offset thời gian: \(Int(offset))ms")

        let now = Date().timeIntervalSince1970 * 1000
        let targetTime = Double(config.targetResetEpochMs) + offset
        let waitTime = targetTime - now

        if waitTime > 0 {
            onStatusUpdate?("Chờ \(Int(waitTime))ms nữa...")
            try? await Task.sleep(nanoseconds: UInt64(waitTime * 1_000_000))
        } else {
            onStatusUpdate?("Đến giờ! Bắn request ngay!")
        }

        guard isSniping else { return }

        onStatusUpdate?("🚀 Đang bắn \(config.concurrency) request...")
        await fireRequests(config: config)

        isSniping = false
        endBackgroundTask()
    }

    private func calibrateTime(config: SniperConfig) async -> Double {
        guard let url = URL(string: "https://api.fc.ea.com/v1/time") else { return 0 }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(config.cookie, forHTTPHeaderField: "Cookie")

        do {
            let (data, _) = try await session.data(for: request)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let serverTime = json["serverTime"] as? Double {
                let localTime = Date().timeIntervalSince1970 * 1000
                return serverTime - localTime
            }
        } catch {
            onStatusUpdate?("Lỗi đồng bộ hóa thời gian: \(error.localizedDescription)")
        }
        return 0
    }

    private func fireRequests(config: SniperConfig) async {
        let count = max(1, config.concurrency)

        let results: [PurchaseResult] = await withTaskGroup(of: PurchaseResult.self) { group in
            for i in 1...count {
                group.addTask {
                    await self.attemptPurchase(workerId: i, config: config)
                }
            }
            var all: [PurchaseResult] = []
            for await result in group {
                all.append(result)
                self.onResult?(result)
                if result.status == "SUCCESS" {
                    self.isSniping = false
                }
            }
            return all
        }

        if let success = results.first(where: { $0.status == "SUCCESS" }) {
            onStatusUpdate?("✅ WINNER! Worker #\(success.workerId) đã mua thành công!")
        } else {
            onStatusUpdate?("❌ Thất bại. Kiểm tra log để xem lỗi.")
        }
    }

    private func attemptPurchase(workerId: Int, config: SniperConfig) async -> PurchaseResult {
        if !isSniping {
            return PurchaseResult(workerId: workerId, status: "CANCELLED", message: "Stopped", rawResponse: nil)
        }

        let payload = buildPayload(config: config)
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            return PurchaseResult(workerId: workerId, status: "ERROR", message: "JSON Serialization failed", rawResponse: nil)
        }

        guard let url = URL(string: config.endpoint) else {
            return PurchaseResult(workerId: workerId, status: "ERROR", message: "Endpoint URL không hợp lệ", rawResponse: nil)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(config.cookie, forHTTPHeaderField: "Cookie")
        request.setValue("https://fc.online.ea.com", forHTTPHeaderField: "Origin")
        request.setValue("https://fc.online.ea.com/", forHTTPHeaderField: "Referer")
        request.httpBody = data

        do {
            let (responseData, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return PurchaseResult(workerId: workerId, status: "ERROR", message: "Invalid Response", rawResponse: nil)
            }
            let bodyStr = String(data: responseData, encoding: .utf8)

            guard httpResponse.statusCode == 200 else {
                return PurchaseResult(workerId: workerId, status: "HTTP_ERROR", message: "HTTP \(httpResponse.statusCode)", rawResponse: bodyStr)
            }

            if let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] {
                let code = json["code"] as? Int
                let success = json["success"] as? Bool
                if code == 0 || success == true {
                    return PurchaseResult(workerId: workerId, status: "SUCCESS", message: "Purchased!", rawResponse: bodyStr)
                } else {
                    let msg = json["message"] as? String ?? "Unknown Biz Error"
                    return PurchaseResult(workerId: workerId, status: "BIZ_FAIL", message: msg, rawResponse: bodyStr)
                }
            }
            return PurchaseResult(workerId: workerId, status: "ERROR", message: "Response không phải JSON", rawResponse: bodyStr)
        } catch {
            return PurchaseResult(workerId: workerId, status: "NETWORK_ERROR", message: error.localizedDescription, rawResponse: nil)
        }
    }

    private func buildPayload(config: SniperConfig) -> [String: Any] {
        let timestamp = Int(Date().timeIntervalSince1970 * 1000)
        let nonce = Int.random(in: 100000...999999)
        return [
            "itemId": config.itemId,
            "price": config.price,
            "currency": config.currency,
            "timestamp": timestamp,
            "nonce": nonce
        ]
    }
}
