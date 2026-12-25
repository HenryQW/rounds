import Foundation
import Testing
@testable import RoundsCore

/// Every source Rounds names must ship its icon: adding a source without one fails here.
@Test(arguments: KnownAgent.allCases)
func knownAgentShipsAnIcon(agent: KnownAgent) {
    let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Resources").standardizedFileURL
    #expect(FileManager.default.fileExists(atPath: resources.appending(path: agent.iconFile).path), "missing Resources/\(agent.iconFile)")
}
