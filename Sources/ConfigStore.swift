import Foundation

struct ConfigModel: Codable, Equatable {
    var endpoint: String
    var itemIdStr: String
    var priceStr: String
    var cookie: String
    var userAgent: String
    var concurrency: Int
    var preFireMs: Int

    static let `default` = ConfigModel(
        endpoint: "https://api.fc.ea.com/v1/market/purchase",
        itemIdStr: "12345678",
        priceStr: "150000",
        cookie: "",
        userAgent: "FCOnline/1.0",
        concurrency: 10,
        preFireMs: 250
    )
}

/// Lưu cấu hình và mốc thời gian vào UserDefaults để không phải nhập lại mỗi lần mở app.
enum ConfigStore {
    private static let configKey = "sniper.config.v2"
    private static let targetDateKey = "sniper.targetDate"

    static func loadConfig() -> ConfigModel? {
        guard let data = UserDefaults.standard.data(forKey: configKey) else { return nil }
        return try? JSONDecoder().decode(ConfigModel.self, from: data)
    }

    static func saveConfig(_ config: ConfigModel) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: configKey)
    }

    static func loadTargetDate() -> Date? {
        UserDefaults.standard.object(forKey: targetDateKey) as? Date
    }

    static func saveTargetDate(_ date: Date) {
        UserDefaults.standard.set(date, forKey: targetDateKey)
    }
}
