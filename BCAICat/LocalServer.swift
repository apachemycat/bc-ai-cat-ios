import Foundation
import Darwin

/// Tiny HTTP server bound to 127.0.0.1:18765 while the host app is alive.
/// Endpoints:
///   GET  /config -> AppConfig JSON
///   POST /ocr    -> {"lines": ["..."]}
///   GET  /ping   -> {"ok":true}
final class LocalServer {
    static let port: UInt16 = 18765

    var onOCR: (([String]) -> Void)?
    var configProvider: (() -> AppConfig)?

    private let queue = DispatchQueue(label: "com.bcaicat.local-server", qos: .utility)
    private var listenFD: Int32 = -1
    private var running = false

    func start() {
        queue.async { [weak self] in
            guard let self = self, !self.running else { return }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = LocalServer.port.bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

            let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else {
                close(fd)
                return
            }
            guard listen(fd, 8) == 0 else {
                close(fd)
                return
            }
            self.listenFD = fd
            self.running = true

            while self.running {
                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let client = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        accept(fd, sa, &clientLen)
                    }
                }
                if client < 0 {
                    if self.running && errno == EINTR { continue }
                    break
                }
                self.handle(client: client)
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.running = false
            if self.listenFD >= 0 {
                shutdown(self.listenFD, SHUT_RDWR)
                close(self.listenFD)
                self.listenFD = -1
            }
        }
    }

    private func handle(client: Int32) {
        defer { close(client) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var headerEnd: Range<Data.Index>?
        var contentLength = 0
        let separator = Data("\r\n\r\n".utf8)

        while data.count < 256 * 1024 {
            let n = recv(client, &buffer, buffer.count, 0)
            if n <= 0 { break }
            data.append(buffer, count: n)
            if headerEnd == nil, let range = data.range(of: separator) {
                headerEnd = range
                let header = String(data: data[..<range.lowerBound], encoding: .utf8) ?? ""
                for line in header.components(separatedBy: "\r\n") {
                    let parts = line.split(separator: ":", maxSplits: 1)
                    if parts.count == 2,
                       parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                        contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                }
            }
            if let range = headerEnd, data.count - range.upperBound >= contentLength {
                break
            }
        }

        guard let range = headerEnd else { return }
        let header = String(data: data[..<range.lowerBound], encoding: .utf8) ?? ""
        let requestLine = header.components(separatedBy: "\r\n").first ?? ""
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0])
        let path = String(parts[1]).components(separatedBy: "?").first ?? ""

        var status = "200 OK"
        var responseBody = Data("{}".utf8)

        if method == "GET" && path == "/ping" {
            responseBody = Data("{\"ok\":true}".utf8)
        } else if method == "GET" && path == "/config" {
            if let config = configProvider?(), let encoded = try? JSONEncoder().encode(config) {
                responseBody = encoded
            }
        } else if method == "POST" && path == "/ocr" {
            let body = data[range.upperBound...]
            if let payload = try? JSONDecoder().decode(OcrPayload.self, from: Data(body)) {
                onOCR?(payload.lines)
            }
        } else {
            status = "404 Not Found"
        }

        let headers = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(responseBody.count)\r\nConnection: close\r\n\r\n"
        let response = Data(headers.utf8) + responseBody
        _ = response.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return send(client, base, raw.count, 0)
        }
    }
}
