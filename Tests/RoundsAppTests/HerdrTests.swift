import Darwin
import Foundation
import Testing
@testable import RoundsCore
@testable import Rounds

@Test
func aWriteToAHerdrThatQuitIsAnError() throws {
    // Short, as a socket path has 103 bytes at most.
    let path = "/tmp/rounds-\(UUID().uuidString.prefix(8)).sock"
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    defer {
        close(listener)
        unlink(path)
    }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    try #require(bound == 0 && listen(listener, 1) == 0)
    let client = try HerdrMonitor.connect(path: path)
    defer { close(client) }
    close(accept(listener, nil, nil))
    #expect(throws: POSIXError.self) { try HerdrMonitor.send(client, "agent.list", [:]) }
}
