import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = SniperViewModel()
    
    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Cấu Hình API")) {
                    TextField("Endpoint URL", text: $viewModel.config.endpoint)
                    TextField("Item ID", text: $viewModel.config.itemIdStr)
                    TextField("Price", text: $viewModel.config.priceStr)
                    TextField("Cookie", text: $viewModel.config.cookie)
                    TextField("User Agent", text: $viewModel.config.userAgent)
                    Stepper("Concurrency: \(viewModel.config.concurrency)", value: $viewModel.config.concurrency, in: 1...50)
                }
                
                Section(header: Text("Thời Gian Reset")) {
                    DatePicker("Target Reset Time", selection: $viewModel.targetDate)
                    Text("Epoch (ms): \(Int(viewModel.targetDate.timeIntervalSince1970 * 1000))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                Section(header: Text("Điều Khiển")) {
                    HStack {
                        Button("Start Sniping") {
                            viewModel.startSniping()
                        }
                        .buttonStyle(.borderedProminent)
                        
                        Button("Stop") {
                            viewModel.stopSniping()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                
                Section(header: Text("Trạng Thái")) {
                    Text(viewModel.status)
                        .font(.system(.body, design: .monospaced))
                        .padding(8)
                        .background(Color.gray.opacity(0.1))
                        .cornerRadius(8)
                    
                    if !viewModel.lastResult.isEmpty {
                        Text("Kết quả cuối: \(viewModel.lastResult)")
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("FC Online Sniper")
        }
    }
}

class SniperViewModel: ObservableObject {
    @Published var config: ConfigModel
    @Published var targetDate: Date = Date().addingTimeInterval(3600)
    @Published var status: String = "Sẵn sàng."
    @Published var lastResult: String = ""
    
    private let sniper = FCOnlineSniper()
    
    init() {
        // Mặc định cấu hình
        self.config = ConfigModel(
            endpoint: "https://api.fc.ea.com/v1/market/purchase",
            itemIdStr: "12345678",
            priceStr: "150000",
            cookie: "",
            userAgent: "FCOnline/1.0",
            concurrency: 10
        )
        
        sniper.onStatusUpdate = { [weak self] msg in
            DispatchQueue.main.async {
                self?.status = msg
            }
        }
        
        sniper.onResult = { [weak self] result in
            DispatchQueue.main.async {
                self?.lastResult = "Worker #\(result.workerId): \(result.status) - \(result.message)"
            }
        }
    }
    
    func startSniping() {
        guard let itemId = Int(config.itemIdStr), let price = Int(config.priceStr) else {
            status = "Lỗi: Item ID hoặc Price không hợp lệ."
            return
        }
        
        let sniperConfig = SniperConfig(
            endpoint: config.endpoint,
            itemId: itemId,
            price: price,
            cookie: config.cookie,
            userAgent: config.userAgent,
            concurrency: config.concurrency,
            targetResetEpochMs: Int(targetDate.timeIntervalSince1970 * 1000)
        )
        
        status = "Đang chuẩn bị..."
        sniper.startSniping(config: sniperConfig)
    }
    
    func stopSniping() {
        sniper.stopSniping()
    }
}

struct ConfigModel {
    var endpoint: String
    var itemIdStr: String
    var priceStr: String
    var cookie: String
    var userAgent: String
    var concurrency: Int
}