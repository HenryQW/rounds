import Foundation
import RoundsCore
import Testing

@Test func onlyANewSessionMakesTheScreensDark() {
    var state = DarkState()
    state.update(sessions: [])
    #expect(!state.isDark)
    state.update(sessions: [1])
    #expect(state.isDark)
    state.update(sessions: [])
    #expect(state.isDark)
    state.set(dark: false)
    state.update(sessions: [2])
    #expect(state.isDark)
}

@Test func anEndHoldsInTheSameSession() throws {
    var state = DarkState()
    state.update(sessions: [1])
    state.set(dark: false)
    state.update(sessions: [1])
    #expect(!state.isDark)
    // Also after Rounds starts again.
    state = try JSONDecoder().decode(DarkState.self, from: JSONEncoder().encode(state))
    state.update(sessions: [1])
    #expect(!state.isDark)
    state.update(sessions: [1, 2])
    #expect(state.isDark)
}

/// When macOS gives no id, each session has the same one.
@Test func aSessionWithNoIDAfterADisconnectIsNew() {
    var state = DarkState()
    state.update(sessions: [0])
    state.set(dark: false)
    state.update(sessions: [])
    state.update(sessions: [0])
    #expect(state.isDark)
}
