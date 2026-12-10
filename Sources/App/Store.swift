import AppKit
import Combine
import ServiceManagement

/// One row in the window: either the original Claude or an account created here.
enum Account: Identifiable, Equatable {
    case main
    case profile(Profile)

    static let mainID = "main"
    static let mainColorHex = "#D97757"

    var id: String {
        switch self {
        case .main: return Account.mainID
        case .profile(let profile): return profile.id
        }
    }

    var title: String {
        switch self {
        case .main: return "Claude"
        case .profile(let profile): return Core.displayName(for: profile.name)
        }
    }

    var colorHex: String {
        switch self {
        case .main: return Account.mainColorHex
        case .profile(let profile): return profile.colorHex
        }
    }

    var appURL: URL {
        switch self {
        case .main: return Core.sourceApp
        case .profile(let profile): return Core.appURL(forName: profile.name)
        }
    }

    /// Letter shown in the menu bar while this account is in front.
    var letter: String {
        switch self {
        case .main: return "C"
        case .profile(let profile): return String(profile.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
        }
    }
}

@MainActor
final class Store: ObservableObject {
    @Published private(set) var profiles: [Profile] = []
    /// Account id → the running app, for accounts that are open right now.
    @Published private(set) var running: [String: NSRunningApplication] = [:]
    /// Account id that receives claude:// links (sign-in links come back this way).
    @Published private(set) var linkOwner: String?
    /// Account id of the Claude in front, if a Claude is in front.
    @Published private(set) var frontmost: String?
    /// Account ids whose copy of Claude is older than the installed one.
    @Published private(set) var stale: Set<String> = []
    @Published var errorMessage: String?
    @Published var linksFollowFocus: Bool {
        didSet { UserDefaults.standard.set(linksFollowFocus, forKey: "linksFollowFocus") }
    }
    @Published private(set) var opensAtLogin = false
    /// True while the link helper is the Mac's default browser.
    @Published private(set) var webLinksRouted = false
    /// True when the user turned link routing on, but the Mac's default browser is no longer the helper.
    @Published private(set) var webLinksLost = false

    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    var accounts: [Account] { [.main] + profiles.map(Account.profile) }
    var claudeInstalled: Bool { FileManager.default.fileExists(atPath: Core.sourceAppPath) }

    init() {
        linksFollowFocus = UserDefaults.standard.object(forKey: "linksFollowFocus") as? Bool ?? true
        opensAtLogin = SMAppService.mainApp.status == .enabled
        load()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
        upgradeLaunchers()
    }

    /// After Claude Accounts itself is updated, give closed accounts the new launcher.
    /// Runs at start and again whenever an account closes; accounts still running are left alone.
    private func upgradeLaunchers() {
        guard let bundled = Bundle.main.url(forResource: "launcher", withExtension: nil),
              let current = try? Data(contentsOf: bundled) else { return }
        for profile in profiles where running[profile.id] == nil {
            let wrapper = Core.appURL(forName: profile.name)
            guard Core.runningPIDs(wrapper: wrapper).isEmpty else { continue }
            let installed = wrapper.appendingPathComponent("Contents/MacOS/launcher")
            if (try? Data(contentsOf: installed)) != current { try? build(profile) }
        }
    }

    // MARK: Saved accounts

    private func load() {
        guard let data = try? Data(contentsOf: Core.profilesFile) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        profiles = (try? decoder.decode([Profile].self, from: data)) ?? []
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: Core.supportDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profiles).write(to: Core.profilesFile, options: .atomic)
    }

    // MARK: Live state

    func refresh() {
        let apps = NSWorkspace.shared.runningApplications
        var nowRunning: [String: NSRunningApplication] = [:]
        for account in accounts {
            let path = account.appURL.standardizedFileURL.path
            if let app = apps.first(where: { !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == path }) {
                nowRunning[account.id] = app
            }
        }
        if Set(nowRunning.keys) != Set(running.keys) || nowRunning.contains(where: { running[$0.key]?.processIdentifier != $0.value.processIdentifier }) {
            let closed = !Set(running.keys).subtracting(nowRunning.keys).isEmpty
            running = nowRunning
            // An account that was open when Claude Accounts started gets the new launcher once it closes.
            if closed { upgradeLaunchers() }
        }

        let frontPath = NSWorkspace.shared.frontmostApplication?.bundleURL?.standardizedFileURL.path
        let front = accounts.first { $0.appURL.standardizedFileURL.path == frontPath }?.id
        if front != frontmost { frontmost = front }

        // Belt and braces for Core.hidePayload: if an inner copy is registered for links, remove it now.
        for profile in profiles {
            let wrapper = Core.appURL(forName: profile.name)
            let payload = Core.runtimeApp(in: wrapper).standardizedFileURL.path
            if NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "claude://x")!).contains(where: { $0.standardizedFileURL.path == payload }) {
                Core.hidePayload(of: wrapper, delays: [0])
            }
        }

        let ownerPath = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "claude://x")!)?.standardizedFileURL.path
        let owner = accounts.first { $0.appURL.standardizedFileURL.path == ownerPath }?.id
        if owner != linkOwner { linkOwner = owner }

        let installed = Core.version(ofApp: Core.sourceApp)
        let nowStale = Set(profiles.filter { profile in
            installed != nil && Core.version(ofApp: Core.runtimeApp(in: Core.appURL(forName: profile.name))) != installed
        }.map(\.id))
        if nowStale != stale { stale = nowStale }

        // By identifier, not by path: any registered copy of the helper counts.
        let routed = NSWorkspace.shared.urlForApplication(toOpen: Routing.webProbe).map(Routing.isOurs) ?? false
        if routed != webLinksRouted { webLinksRouted = routed }
        let settings = Routing.loadSettings()
        if routed, let settings, settings.wanted != true {
            try? Routing.save(LinkSettings(fallbackBrowser: settings.fallbackBrowser, wanted: true))
        }
        let lost = !routed && settings?.wanted == true
        if lost != webLinksLost { webLinksLost = lost }

        routeLinks()
    }

    // MARK: Web links (which browser each account's links open in)

    var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(Routing.helperName).app")
    }

    /// Name of the browser that gets every link that does not come from an account.
    var usualBrowserName: String {
        Routing.fallbackBrowser().deletingPathExtension().lastPathComponent
    }

    /// Turning this on makes the helper the Mac's default browser. macOS asks the user to confirm.
    func setWebLinksRouted(_ on: Bool) {
        let workspace = NSWorkspace.shared
        let target: URL
        if on {
            guard FileManager.default.fileExists(atPath: helperURL.path) else {
                errorMessage = "The link helper is missing from Claude Accounts. Rebuild and reinstall it."
                return
            }
            // Remember today's default browser: it keeps getting every link that is not from an account.
            let current = workspace.urlForApplication(toOpen: Routing.webProbe).flatMap { Routing.isOurs($0) ? nil : $0 }
            do {
                try Routing.save(LinkSettings(fallbackBrowser: (current ?? Routing.fallbackBrowser()).path, wanted: true))
            } catch {
                errorMessage = "Could not remember your current browser, so nothing was changed: \(error.localizedDescription)"
                return
            }
            LSRegisterURL(helperURL as CFURL, true)
            target = helperURL
        } else {
            target = Routing.fallbackBrowser()
            try? Routing.save(LinkSettings(fallbackBrowser: target.path, wanted: false))
        }
        workspace.setDefaultApplication(at: target, toOpenURLsWithScheme: "http") { [weak self] _ in
            // An error here is usually the user choosing "Keep" in the macOS question. Show the real state.
            Task { @MainActor in
                guard let self else { return }
                self.refresh()
                // "Keep" on the way in means the user does not want it after all.
                if on, !self.webLinksRouted {
                    try? Routing.save(LinkSettings(fallbackBrowser: Routing.fallbackBrowser().path, wanted: false))
                    self.refresh()
                }
            }
        }
    }

    /// Sign-in links come back from the browser as claude:// links, and macOS gives them to one app.
    /// Keep that app the Claude you used last, and never an account that has been closed.
    private func routeLinks() {
        guard claudeInstalled else { return }
        var wanted: String?
        if linksFollowFocus, let front = frontmost, running[front] != nil, front != linkOwner {
            wanted = front
        } else if let owner = linkOwner, owner != Account.mainID, running[owner] == nil {
            wanted = Account.mainID
        } else if linkOwner == nil {
            wanted = Account.mainID
        }
        guard let wanted, let account = accounts.first(where: { $0.id == wanted }) else { return }
        linkOwner = wanted
        NSWorkspace.shared.setDefaultApplication(at: account.appURL, toOpenURLsWithScheme: "claude") { _ in }
    }

    // MARK: Actions

    func open(_ account: Account) {
        if let app = running[account.id] {
            app.activate(options: [.activateAllWindows])
            return
        }
        guard FileManager.default.fileExists(atPath: account.appURL.path) else {
            errorMessage = "\(account.title) is missing from \(account.appURL.deletingLastPathComponent().path). Edit the account and save it to rebuild it."
            return
        }
        NSWorkspace.shared.openApplication(at: account.appURL, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in self?.errorMessage = "Could not open \(account.title): \(error.localizedDescription)" }
        }
    }

    /// Asks that one account to quit, the same as choosing Quit in its menu.
    func quit(_ account: Account) {
        running[account.id]?.terminate()
    }

    func reveal(_ account: Account) {
        NSWorkspace.shared.activateFileViewerSelecting([account.appURL])
    }

    func nameProblem(_ name: String, excluding id: String? = nil) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Give the account a name." }
        let display = Core.displayName(for: trimmed).lowercased()
        if display == "claude" { return "That name is taken by your original Claude." }
        if profiles.contains(where: { $0.id != id && Core.displayName(for: $0.name).lowercased() == display }) {
            return "You already have an account with that name."
        }
        return nil
    }

    func create(name: String, colorHex: String, browser: BrowserChoice) -> Bool {
        guard claudeInstalled else { errorMessage = CoreError.claudeMissing.localizedDescription; return false }
        var profile = Profile(id: String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased(),
                              name: name.trimmingCharacters(in: .whitespacesAndNewlines), colorHex: colorHex,
                              browserApp: browser.appPath, browserProfile: browser.profileDir)
        do {
            try build(profile)
            let made = try makeBrowserProfile(browser, for: &profile)
            profiles.append(profile)
            try save()
            refresh()
            if made, let app = profile.browserApp, let dir = profile.browserProfile { Browsers.openProfile(appPath: app, dir: dir) }
            return true
        } catch {
            try? FileManager.default.removeItem(at: Core.appURL(forName: profile.name))
            errorMessage = "Could not create the account: \(error.localizedDescription)"
            return false
        }
    }

    func update(_ profile: Profile, name: String, colorHex: String, browser: BrowserChoice) -> Bool {
        var changed = profile
        changed.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        changed.colorHex = colorHex
        changed.browserApp = browser.appPath
        changed.browserProfile = browser.profileDir
        // The name and color live inside the account's app, so they need it closed. The browser does not.
        let appChanged = changed.name != profile.name || changed.colorHex != profile.colorHex
        if appChanged, running[profile.id] != nil {
            errorMessage = "Quit \(Core.displayName(for: profile.name)) before renaming or recoloring it. Its browser can be changed while it is open."
            return false
        }
        do {
            if appChanged {
                let oldURL = Core.appURL(forName: profile.name), newURL = Core.appURL(forName: changed.name)
                if oldURL != newURL, FileManager.default.fileExists(atPath: oldURL.path) {
                    try FileManager.default.moveItem(at: oldURL, to: newURL)
                }
                try build(changed)
            }
            let made = try makeBrowserProfile(browser, for: &changed)
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = changed }
            try save()
            refresh()
            if made, let app = changed.browserApp, let dir = changed.browserProfile { Browsers.openProfile(appPath: app, dir: dir) }
            return true
        } catch {
            errorMessage = "Could not save the account: \(error.localizedDescription)"
            return false
        }
    }

    /// For "new profile for this account": makes the browser profile, named like the account, and
    /// puts it on the account. Returns whether one was made.
    private func makeBrowserProfile(_ browser: BrowserChoice, for profile: inout Profile) throws -> Bool {
        guard browser.createsProfile, let app = browser.appPath else { return false }
        profile.browserProfile = try Browsers.makeProfile(appPath: app, named: Core.displayName(for: profile.name))
        return true
    }

    /// Moves the account's app and its data folder (sign-in, chats cache, settings) to the Trash.
    func delete(_ profile: Profile) {
        guard running[profile.id] == nil else {
            errorMessage = "Quit \(Core.displayName(for: profile.name)) before deleting it."
            return
        }
        let fm = FileManager.default
        do {
            for url in [Core.appURL(forName: profile.name), Core.dataDir(id: profile.id)] where fm.fileExists(atPath: url.path) {
                try fm.trashItem(at: url, resultingItemURL: nil)
            }
            profiles.removeAll { $0.id == profile.id }
            try save()
            refresh()
        } catch {
            errorMessage = "Could not delete the account: \(error.localizedDescription)"
        }
    }

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            errorMessage = "Could not change the open-at-login setting: \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Building an account app

    /// Creates or repairs the account's app. Safe to run again: it keeps the data folder and the copy of Claude.
    private func build(_ profile: Profile) throws {
        let fm = FileManager.default
        let wrapper = Core.appURL(forName: profile.name)
        let contents = wrapper.appendingPathComponent("Contents")
        try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try fm.createDirectory(at: Core.dataDir(id: profile.id), withIntermediateDirectories: true)

        guard let launcherSource = Bundle.main.url(forResource: "launcher", withExtension: nil) else {
            throw CoreError.copyFailed("the launcher is missing from Claude Accounts.app")
        }
        // Copy beside it, then swap it in, so an account opened meanwhile never finds no launcher.
        let launcher = contents.appendingPathComponent("MacOS/launcher")
        let incoming = contents.appendingPathComponent("MacOS/launcher.incoming")
        try? fm.removeItem(at: incoming)
        try fm.copyItem(at: launcherSource, to: incoming)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: incoming.path)
        if rename(incoming.path, launcher.path) != 0 {
            try? fm.removeItem(at: incoming)
            throw CoreError.copyFailed("could not install the launcher: \(String(cString: strerror(errno)))")
        }

        let config = LaunchConfig(id: profile.id, displayName: Core.displayName(for: profile.name),
                                  dataDir: Core.dataDir(id: profile.id).path, sourceApp: Core.sourceAppPath)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: contents.appendingPathComponent("profile.json"), options: .atomic)

        let icon = contents.appendingPathComponent("Resources/AppIcon.icns")
        try? fm.removeItem(at: icon)
        IconMaker.writeICNS(color: NSColor(hex: profile.colorHex), to: icon)

        if Core.needsRuntimeSync(wrapper: wrapper, source: Core.sourceApp) {
            try Core.syncRuntime(wrapper: wrapper, source: Core.sourceApp)
        }
        try Core.writeSkeleton(wrapper: wrapper, id: profile.id, displayName: config.displayName)

        // Tell macOS the app changed so the Dock, Spotlight and Finder pick up the name and icon.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: wrapper.path)
        LSRegisterURL(wrapper as CFURL, true)
    }
}
