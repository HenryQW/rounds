import AppKit
import RoundsUI
import SwiftUI
import TestDefaults
import Testing
@testable import Rounds
@testable import RoundsCore

@MainActor private func hosted(_ view: some View) throws -> Hosted {
    Element.turnOn()
    let page = try Hosted(.autoGit) { _ in }
    page.show(view)
    return page
}

@MainActor private func press(_ label: String, in page: Hosted) throws {
    try #require(page.elements.first { $0.label == label && $0.isButton }, "\(label): \(page.texts)").press()
    page.settle()
}

@MainActor private func says(_ text: String, _ page: Hosted) -> Bool { page.texts.contains { $0.contains(text) } }

// MARK: Dark Screens

/// A Mac with no real screen: it only counts the covers.
@MainActor private func fakeDark(covers: @escaping @MainActor () -> Void = {}) -> DarkScreens {
    DarkScreens(defaults: MemoryDefaults(), mac: .init(sessions: { [] }, displays: { [1: .zero] }, cover: { if !$0.isEmpty { covers() } }, covered: { Set($0.keys) },
                                                       isLocked: { false }, lock: { true }, tell: { _ in }, setShortcut: { _ in }, uptime: { 0 }))
}

@MainActor @Test func theDarkScreensPageSaysTheStateAndItsButtonChangesIt() throws {
    var covers = 0
    let dark = fakeDark { covers += 1 }
    let hotkey = HotkeyManager(id: 77, key: "test", standard: Shortcut(keyCode: 2, modifiers: 0, key: "D"), defaults: MemoryDefaults())
    let page = try hosted(SettingsPageForm("Dark Screens", "") { DarkScreensSettings(dark: dark, hotkey: hotkey, recorder: RecorderState()) })
    defer { page.close(); if dark.isDark { dark.toggle() } }
    #expect(says("Screens are normal", page) && !says("With no shortcut", page))
    try press("Darken Screens", in: page)
    #expect(dark.isDark && covers == 1)
    #expect(says("Screens are dark", page) && !says("Screens are normal", page))
    try press("Light Up Screens", in: page)
    #expect(!dark.isDark && says("Screens are normal", page))
    // The pill or the shortcut changes it while the page is open.
    dark.toggle()
    hotkey.register(nil)
    page.settle()
    #expect(says("Screens are dark", page) && says("With no shortcut", page))
}

// MARK: Keep Awake

@MainActor @Test func theKeepAwakePageFollowsTheAppsAndThePill() throws {
    var running: Set<String> = []
    let input = UserInput(mac: .init(idle: { 0 }, uptime: { 0 }, postMove: {}))
    let awake = KeepAwake(defaults: MemoryDefaults(), mac: .init(now: { Date(timeIntervalSince1970: 1_800_000_000) }, running: { running }, input: input,
                                                               buttonDown: { false }, canPost: { false }))
    awake.apps = ["Example Studio", "Sample Render"]
    let dark = fakeDark()
    let page = try hosted(SettingsPageForm("Keep Awake", "") { KeepAwakeSettings(awake: awake, dark: dark, state: SettingsState.shared) })
    defer { page.close(); awake.apps = []; awake.stop(); if dark.isDark { dark.toggle() } }
    #expect(says("The Mac can sleep", page) && says("Nothing keeps it awake now.", page) && page.texts.filter { $0 == "Not running" }.count == 2)
    #expect(page.texts.contains("Keep Mac Awake"))

    running = ["Example Studio"]
    awake.tick()
    page.settle()
    #expect(says("Awake for Example Studio", page))
    #expect(page.texts.contains("Running") && page.texts.filter { $0 == "Not running" }.count == 1)

    try press("Stop Keeping Awake", in: page)
    #expect(awake.session.hold == nil && says("The Mac can sleep", page) && says("You stopped it", page))

    awake.start(minutes: 65)
    page.settle()
    // The app still runs at the end, so the page does not promise sleep.
    #expect(says("Awake, 1 h 5 min left", page) && !says("can sleep again", page))
    running = []
    awake.tick()
    page.settle()
    #expect(says("can sleep again", page))

    awake.stop()
    dark.toggle()
    page.settle()
    #expect(says("Awake while the screens are dark", page) && !says("The Mac can sleep", page))

    try press("Remove Sample Render", in: page)
    #expect(awake.apps == ["Example Studio"])
}

// MARK: Organizations

/// Two organizations with a project each, and one project in none.
@MainActor private final class Organizations {
    let base: URL, state: OrganizationSettingsState
    let telegram = makeOrganizationDestination(service: "push-telegram", fields: ["chat": "1"], title: "Telegram", detail: "")!
    let linear = makeOrganizationDestination(service: "ticket-linear", fields: ["key": "a"], title: "Linear", detail: "")!
    var ids: [UUID] { state.policy.organizations.map(\.id) }

    init() throws {
        base = URL(filePath: NSTemporaryDirectory()).resolvingSymlinksInPath().appending(path: "rounds-test-\(UUID())")
        for name in ["atlas", "sketchbook", "notes"] { try FileManager.default.createDirectory(at: base.appending(path: name), withIntermediateDirectories: true) }
        state = OrganizationSettingsState(directory: base)
        try state.store.update {
            for (name, folder) in [("Example Labs", "atlas"), ("Example Studio", "sketchbook")] {
                try $0.addRule(organizationID: $0.addOrganization(name: name), match: .directory(self.path(folder)))
            }
        }
        state.reload()
    }

    func path(_ name: String) -> String { base.appending(path: name).path }

    func edit(_ change: (inout OrganizationPolicy) throws -> Void) throws {
        try state.store.update(change)
        state.reload()
    }

    func page(_ destinations: [OrganizationDestination]) -> OrganizationsPage {
        OrganizationsPage(state: state, projects: [path("notes")], destinations: destinations)
    }

    func remove() { try? FileManager.default.removeItem(at: base) }
}

@MainActor @Test func aCardNeverSaysThatNothingLeavesWhileAServiceIsAllowed() throws {
    let o = try Organizations()
    defer { o.remove() }
    let labs = o.ids[0], all = [o.telegram, o.linear]
    func check(_ what: String) {
        for (id, folder) in zip(o.ids, ["atlas", "sketchbook"]) {
            let sends = OrganizationSends(o.state.policy, id, destinations: all)
            let leaves = all.contains {
                o.state.policy.allowsTransmission(sessionDirectory: o.path(folder), gitRemote: .unknown, service: $0.service, destinationIdentity: $0.identity)
            }
            #expect(sends.line.contains("nothing leaves this Mac") == !leaves && sends.sends == leaves, "\(what), \(folder)")
        }
    }
    check("no permission")
    try o.edit { try $0.grant(organizationID: labs, service: o.linear.service, destinationIdentity: o.linear.identity) }
    check("one permission")
    #expect(OrganizationSends(o.state.policy, labs, destinations: all).services == [.init(name: "Telegram", allowed: false), .init(name: "Linear", allowed: true)])
    // Rounds cannot name the destination now (Keychain not read, offline), and the permission is there.
    #expect(OrganizationSends(o.state.policy, labs, destinations: []).services == [.init(name: "Linear", allowed: true)])
    #expect(OrganizationSends(o.state.policy, labs, destinations: []).sends)
    // The permission of another account does not count.
    let other = try #require(makeOrganizationDestination(service: "ticket-linear", fields: ["key": "b"], title: "Linear", detail: ""))
    #expect(!OrganizationSends(o.state.policy, labs, destinations: [other]).sends)
    // The folder of the other organization is gone: all sends are blocked.
    try FileManager.default.removeItem(atPath: o.path("sketchbook"))
    check("a folder is gone")
    #expect(OrganizationSends(o.state.policy, labs, destinations: all).isBlocked)
}

@MainActor @Test func theOrganizationsPageFollowsAPermissionAndAFolder() async throws {
    let o = try Organizations()
    let page = try hosted(o.page([o.telegram]))
    defer { page.close(); o.remove() }
    page.window.setContentSize(NSSize(width: 730, height: 900))
    page.settle()
    #expect(page.texts.filter { $0.contains("No service is allowed") }.count == 2 && !says("Telegram", page))
    for name in ["Move atlas", "Move sketchbook", "Move notes"] { #expect(page.texts.contains(name)) }
    try o.edit { try $0.grant(organizationID: o.ids[0], service: o.telegram.service, destinationIdentity: o.telegram.identity) }
    page.settle()
    #expect(says("Sends session information", page) && says("Telegram", page))
    // A drive goes and comes back while the page is open.
    try FileManager.default.moveItem(atPath: o.path("atlas"), toPath: o.path("away"))
    try await Task.sleep(for: .seconds(2.5))
    page.settle()
    #expect(says("All projects stay local", page) && page.texts.filter { $0.contains("Blocked now") }.count == 2 && !says("Sends session", page))
    // Each project stays in the card of its organization.
    #expect(o.state.policy.grouped(["atlas", "sketchbook", "notes"].map(o.path)) == [o.ids[0]: [o.path("atlas")], o.ids[1]: [o.path("sketchbook")], nil: [o.path("notes")]])
    try FileManager.default.moveItem(atPath: o.path("away"), toPath: o.path("atlas"))
    try await Task.sleep(for: .seconds(2.5))
    page.settle()
    #expect(says("Sends session information", page) && !says("All projects stay local", page))
    try press("Permissions for Example Studio…", in: page)
    #expect(o.state.permissionOrganization?.name == "Example Studio")
    try press("Add Organization…", in: page)
    #expect(o.state.addingOrganization)
}

@MainActor @Test func anOrganizationWithNoProjectSaysThatNothingLeaves() throws {
    let o = try Organizations()
    let page = try hosted(o.page([o.telegram]))
    defer { page.close(); o.remove() }
    page.window.setContentSize(NSSize(width: 730, height: 900))
    try o.edit { try $0.grant(organizationID: o.ids[0], service: o.telegram.service, destinationIdentity: o.telegram.identity) }
    page.settle()
    #expect(says("Sends session information", page) && !says("No project: nothing leaves", page))
    try o.edit { try $0.assignDirectory(o.path("atlas"), to: nil) }
    page.settle()
    #expect(!says("Sends session information", page) && says("No project: nothing leaves this Mac.", page))
    #expect(says("Telegram", page), "the allowed services stay")
    #expect(!OrganizationSends(o.state.policy, o.ids[0], destinations: [o.telegram]).sends, "the mark is the lock")
}

/// A drag of one text, as AppKit gives it to the page.
@MainActor private final class Drag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?
    init(_ text: String, at point: NSPoint, in window: NSWindow) {
        (draggingLocation, draggingDestinationWindow) = (point, window)
        draggingPasteboard.setString(text, forType: .string)
    }
    let draggingSourceOperationMask: NSDragOperation = [.copy, .move, .generic]
    var draggedImageLocation: NSPoint { draggingLocation }
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    func resetSpringLoading() {}
}

@MainActor @Test func aProjectGoesToTheCardThatItIsDroppedOn() async throws {
    let o = try Organizations()
    let page = try hosted(o.page([]))
    defer { page.close(); o.remove() }
    page.window.setContentSize(NSSize(width: 730, height: 900))
    page.settle()
    let notes = o.path("notes")
    func drop(on text: String) async throws {
        let frame = try #require(page.elements.first { $0.label.hasPrefix(text) || $0.text.hasPrefix(text) }).frame
        let point = page.window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        let drag = Drag(notes, at: point, in: page.window)
        let targets = page.views.filter { !$0.registeredDraggedTypes.isEmpty && $0.convert($0.bounds, to: nil).contains(point) }
        for view in targets.reversed() where view.draggingEntered(drag) != [] {
            _ = view.draggingUpdated(drag)
            #expect(view.prepareForDragOperation(drag) && view.performDragOperation(drag))
            view.concludeDragOperation(drag)
            break
        }
        try await Task.sleep(for: .milliseconds(300))
        page.settle()
        drag.draggingPasteboard.releaseGlobally()
    }
    try await drop(on: "Example Studio")
    #expect(o.state.policy.grouped([notes]) == [o.ids[1]: [notes]], "\(o.state.error ?? "")")
    try await drop(on: "atlas")
    #expect(o.state.policy.grouped([notes]) == [o.ids[0]: [notes]])
    try await drop(on: "Keep local")
    #expect(o.state.policy.grouped([notes]) == [nil: [notes]])
}
