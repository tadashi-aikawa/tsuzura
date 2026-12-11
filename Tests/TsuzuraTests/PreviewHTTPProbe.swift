import Foundation
import Network
import Testing

/// 各HTTPリクエストに空の応答を返して接続を閉じる。ループバック以外では待ち受けない。
@MainActor
final class PreviewHTTPProbe {
    private let listener: NWListener
    private(set) var requests = 0

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { bytes, _, _, _ in
                guard bytes?.isEmpty == false else { connection.cancel(); return }
                MainActor.assumeIsolated { self?.requests += 1 }
                let response = Data("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n".utf8)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .main)
    }

    func url() async throws -> URL {
        try await waitFor { (self.listener.port?.rawValue ?? 0) > 0 }
        guard let port = listener.port else { throw URLError(.cannotConnectToHost) }
        return URL(string: "http://127.0.0.1:\(port.rawValue)/preview-probe")!
    }

    func stop() { listener.cancel() }
}
