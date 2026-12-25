import Foundation

/// One entry of frpc's `GET /api/status`, e.g.
/// `{"name":"vnc-5901","type":"tcp","status":"running","err":"","local_addr":"127.0.0.1:5900","plugin":"","remote_addr":"0.0.0.0:5901"}`.
struct ProxyStatus: Codable, Identifiable, Equatable {
    let name: String
    let type: String
    let status: String
    let err: String
    let local_addr: String
    let plugin: String?
    let remote_addr: String

    var id: String { "\(type)/\(name)" }

    var isRunning: Bool { status.caseInsensitiveCompare("running") == .orderedSame }

    var isError: Bool {
        !err.isEmpty || status.lowercased().contains("error") || status.lowercased().contains("failed")
    }
}

enum AdminAPIError: LocalizedError {
    case notReachable(String)
    case unauthorized
    case badStatus(Int)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .notReachable(let reason): return "管理接口不可达：\(reason)"
        case .unauthorized: return "管理接口认证失败（401）"
        case .badStatus(let code): return "管理接口返回 HTTP \(code)"
        case .decoding(let reason): return "无法解析管理接口响应：\(reason)"
        }
    }
}

/// Talks to frpc's local admin API (bound to 127.0.0.1, optional Basic Auth).
struct FrpAdminClient {
    let config: AdminAPIConfig
    private let session: URLSession
    private static let decoder = JSONDecoder()

    init(config: AdminAPIConfig) {
        self.config = config
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2.5
        configuration.timeoutIntervalForResource = 4
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    func health() async -> Bool {
        (try? await perform("healthz")) != nil
    }

    /// All proxies across every type; empty when frpc has not logged in yet.
    func status() async throws -> [ProxyStatus] {
        let (data, _) = try await perform("api/status")
        do {
            let decoded = try Self.decoder.decode([String: [ProxyStatus]].self, from: data)
            return decoded.values.flatMap { $0 }
        } catch {
            throw AdminAPIError.decoding(String(describing: error))
        }
    }

    private func perform(_ path: String) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: config.baseURL.absoluteString + "/" + path) else {
            throw AdminAPIError.notReachable("地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let user = config.user, let password = config.password, !user.isEmpty, !password.isEmpty {
            let credentials = Data("\(user):\(password)".utf8).base64EncodedString()
            request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AdminAPIError.notReachable("非 HTTP 响应")
            }
            switch http.statusCode {
            case 200:
                return (data, http)
            case 401:
                throw AdminAPIError.unauthorized
            default:
                throw AdminAPIError.badStatus(http.statusCode)
            }
        } catch let error as AdminAPIError {
            throw error
        } catch {
            let nsError = error as NSError
            guard nsError.domain == NSURLErrorDomain else {
                throw AdminAPIError.notReachable(nsError.localizedDescription)
            }
            switch nsError.code {
            case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorNetworkConnectionLost,
                 NSURLErrorTimedOut, NSURLErrorNotConnectedToInternet, NSURLErrorCannotLoadFromNetwork:
                throw AdminAPIError.notReachable("无法连接 \(config.baseURL.host ?? config.addr):\(config.port)（frpc 未运行或管理接口未开启）")
            default:
                throw AdminAPIError.notReachable(nsError.localizedDescription)
            }
        }
    }
}
