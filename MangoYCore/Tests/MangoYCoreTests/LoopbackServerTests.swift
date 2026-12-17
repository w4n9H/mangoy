import XCTest
import Darwin
@testable import MangoYCore

/// P1-1：LoopbackServer 的看门狗不再静默掐断推理，客户端能拿到 503 JSON，任务会被取消释放并发位。
final class LoopbackServerTests: XCTestCase {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        func trySet() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if value { return false }
            value = true
            return true
        }
    }

    private func freePort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        var got = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &got) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        XCTAssertEqual(named, 0)
        return UInt16(bigEndian: got.sin_port)
    }

    private func started(_ server: LoopbackServer) async {
        let ready = expectation(description: "listening")
        let once = Flag()
        server.start { state in
            if case .listening = state, once.trySet() {
                ready.fulfill()
            }
        }
        await fulfillment(of: [ready], timeout: 5)
    }

    func testHandlerTimeoutReturns503JSONAndCancelsHandler() async throws {
        let port = try freePort()
        let cancelled = expectation(description: "handler cancelled")
        let handler: LoopbackServer.Handler = { _ in
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                cancelled.fulfill()
            }
            return .json(status: 200, object: ["ok": true])
        }
        let server = LoopbackServer(port: port, headerTimeout: 1, requestTimeout: 2,
                                    handlerTimeout: 0.3, handler: handler)
        defer { server.stop() }
        await started(server)

        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/v1/ask")))
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.httpBody = Data("{}".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)

        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 503)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let error = try XCTUnwrap(object["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "timeout")
        await fulfillment(of: [cancelled], timeout: 2)
    }

    func testClientDisconnectCancelsHandler() async throws {
        let port = try freePort()
        let began = expectation(description: "handler started")
        let cancelled = expectation(description: "handler cancelled")
        let handler: LoopbackServer.Handler = { _ in
            began.fulfill()
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                cancelled.fulfill()
            }
            return .json(status: 200, object: ["ok": true])
        }
        let server = LoopbackServer(port: port, headerTimeout: 1, requestTimeout: 2,
                                    handlerTimeout: 10, handler: handler)
        defer { server.stop() }
        await started(server)

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(connected, 0)
        let request = "GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        let sent = request.withCString { Darwin.send(fd, $0, strlen($0), 0) }
        XCTAssertGreaterThan(sent, 0)

        await fulfillment(of: [began], timeout: 3)
        close(fd)
        await fulfillment(of: [cancelled], timeout: 3)
    }
}
