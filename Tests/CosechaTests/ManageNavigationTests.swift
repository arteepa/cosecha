import Foundation
import Testing
@testable import Cosecha

@MainActor
@Suite struct ManageNavigationTests {
    let defaults: UserDefaults

    init() {
        let name = "ManageNavigationTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
    }

    @Test func startsOnProjects() {
        #expect(ManageNavigation(defaults: defaults).section == .projects)
    }

    @Test func remembersTheLastPage() {
        ManageNavigation(defaults: defaults).section = .billing
        #expect(ManageNavigation(defaults: defaults).section == .billing)
    }

    @Test func ignoresUnknownStoredPages() {
        defaults.set("timer", forKey: "manageSection")
        #expect(ManageNavigation(defaults: defaults).section == .projects)
    }

    @Test func sidebarGroupsWorkspaceBeforeSettings() {
        let groups = ManageSection.allCases.map(\.group)
        #expect(groups == groups.sorted { $0 == .workspace && $1 == .app })
        #expect(ManageSection.allCases.count <= 9) // ⌘1…⌘9
    }
}
