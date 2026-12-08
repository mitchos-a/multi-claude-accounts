import SwiftUI
import AppKit

@main
enum Entry {
    static func main() {
        // Build-time helper: ClaudeAccounts --make-icon /path/to/out.icns  (this app's own "CA" icon)
        let arguments = CommandLine.arguments
        if arguments.count == 3, arguments[1] == "--make-icon" {
            exit(IconMaker.writeMonogramICNS("CA", color: NSColor(hex: "#3A3A44"), to: URL(fileURLWithPath: arguments[2])) ? 0 : 1)
        }
        // Troubleshooting helper: ClaudeAccounts --doctor
        if arguments.count == 2, arguments[1] == "--doctor" {
            exit(Doctor.run())
        }
        // Troubleshooting helper: ClaudeAccounts --browsers  (what "Open links in" offers)
        if arguments.count == 2, arguments[1] == "--browsers" {
            Browsers.choices().forEach { print($0.label) }
            exit(0)
        }
        ClaudeAccountsApp.main()
    }
}

struct ClaudeAccountsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()

    var body: some Scene {
        Window("Claude Accounts", id: "main") {
            ContentView().environmentObject(store)
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarContent().environmentObject(store)
        } label: {
            MenuBarLabel().environmentObject(store)
        }
    }
}

// MARK: Dock icon

/// Whether Claude Accounts shows in the Dock and in Command-Tab. Shown by default, like any app.
/// Hidden, it lives only in the menu bar, where "Manage Accounts…" opens its window.
enum DockIcon {
    static let hiddenKey = "hideDockIcon"

    static var hidden: Bool { UserDefaults.standard.bool(forKey: hiddenKey) }

    @MainActor
    static func apply(hidden: Bool) {
        NSApp.setActivationPolicy(hidden ? .accessory : .regular)
        // Changing the policy can send an open window behind other apps. Bring it back to the front.
        if NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
            DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set before the first window appears, so a hidden Dock icon never flashes up at launch.
    func applicationWillFinishLaunching(_ notification: Notification) {
        if DockIcon.hidden { NSApp.setActivationPolicy(.accessory) }
    }
}

// MARK: Menu bar

struct MenuBarLabel: View {
    @EnvironmentObject var store: Store

    var body: some View {
        if let front = store.accounts.first(where: { $0.id == store.frontmost }) {
            Image(nsImage: IconMaker.badge(letter: front.letter, hex: front.colorHex))
        } else {
            Image(systemName: "person.2.fill")
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(store.accounts) { account in
            Button {
                store.open(account)
            } label: {
                Text(store.running[account.id] != nil ? "\(account.title)  ·  running" : account.title)
            }
        }
        Divider()
        Button("Manage Accounts…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit Claude Accounts") { NSApp.terminate(nil) }
    }
}

// MARK: Window

enum FormTarget: Identifiable {
    case new
    case edit(Profile)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let profile): return profile.id
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var form: FormTarget?
    @State private var pendingDelete: Profile?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude Accounts").font(.title2.weight(.semibold))
                    Text("Each account is its own app, with its own sign-in and its own color.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    form = .new
                } label: {
                    Label("New Account", systemImage: "plus")
                }
                .controlSize(.large)
                .disabled(!store.claudeInstalled)
            }
            .padding(20)

            Divider()

            ScrollView {
                VStack(spacing: 8) {
                    if !store.claudeInstalled {
                        Text("Claude isn't installed at /Applications/Claude.app. Install it to create or open accounts.")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 4)
                    }
                    ForEach(store.accounts) { account in
                        AccountRow(account: account, onEdit: { form = .edit($0) }, onDelete: { pendingDelete = $0 })
                    }
                    if store.profiles.isEmpty && store.claudeInstalled {
                        Text("Add an account for each extra Claude login. Your original Claude stays exactly as it is.")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                    }
                }
                .padding(16)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "link").foregroundStyle(.secondary)
                    Text(linkSummary).font(.callout)
                }
                Text("When you sign in, your browser sends you back to Claude with a link. Use a private browser window to sign in to a second account, or you'll be signed in as the account your browser already knows.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Open each account's links in its own browser", isOn: Binding(get: { store.webLinksRouted }, set: { store.setWebLinksRouted($0) }))
                    Text(store.webLinksRouted
                         ? "On. Links from an account open in the browser set for it under Edit. All other links go to \(store.usualBrowserName)."
                         : "Makes “Claude Accounts Links” your Mac's default browser, so it can send each account's links to the browser you set for it. Every other link still opens in \(store.usualBrowserName). macOS will ask you to confirm.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                    if store.webLinksLost {
                        Text("This was on, but your Mac's default browser has been changed back to \(store.usualBrowserName). An update or another browser can do that. Tick it to turn it on again.")
                            .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 20)
                    }
                    HStack(spacing: 20) {
                        Toggle("Send sign-in links to the Claude I used last", isOn: $store.linksFollowFocus)
                        Toggle("Open Claude Accounts at login", isOn: Binding(get: { store.opensAtLogin }, set: { store.setOpensAtLogin($0) }))
                    }
                    Toggle("Hide Claude Accounts from the Dock", isOn: $store.hidesDockIcon)
                    if store.hidesDockIcon {
                        Text("It stays in the menu bar. Choose “Manage Accounts…” there to open this window.")
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 20)
                    }
                }
                .toggleStyle(.checkbox).font(.callout)
            }
            .padding(16)
        }
        .frame(width: 620, height: 640)
        .sheet(item: $form) { target in
            ProfileForm(target: target).environmentObject(store)
        }
        .confirmationDialog(
            "Delete \(pendingDelete.map { Core.displayName(for: $0.name) } ?? "")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { profile in
            Button("Move to Trash", role: .destructive) { store.delete(profile) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its app and its data folder (sign-in and settings on this Mac) go to the Trash. Chats stay in the Claude account online.")
        }
        .alert("Claude Accounts", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private var linkSummary: String {
        guard let owner = store.accounts.first(where: { $0.id == store.linkOwner }) else {
            return "Sign-in links currently go to another app."
        }
        return "Sign-in links currently go to \(owner.title)."
    }
}

struct AccountRow: View {
    @EnvironmentObject var store: Store
    let account: Account
    let onEdit: (Profile) -> Void
    let onDelete: (Profile) -> Void

    private var isRunning: Bool { store.running[account.id] != nil }

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text(account.title).font(.headline)
                HStack(spacing: 6) {
                    Circle().fill(isRunning ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button(isRunning ? "Show" : "Open") { store.open(account) }
                .disabled(!store.claudeInstalled)

            Menu {
                if isRunning {
                    Button("Quit \(account.title)") { store.quit(account) }
                    Divider()
                }
                Button("Show in Finder") { store.reveal(account) }
                if case .profile(let profile) = account {
                    Button("Show Data Folder") { NSWorkspace.shared.activateFileViewerSelecting([Core.dataDir(id: profile.id)]) }
                    Divider()
                    Button("Edit…") { onEdit(profile) }
                    Button("Delete…", role: .destructive) { onDelete(profile) }.disabled(isRunning)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }

    private var icon: NSImage {
        switch account {
        case .main: return NSWorkspace.shared.icon(forFile: Core.sourceAppPath)
        case .profile(let profile): return IconMaker.preview(hex: profile.colorHex)
        }
    }

    private var status: String {
        var parts: [String] = []
        if case .main = account { parts.append("Your original Claude") }
        parts.append(isRunning ? "Running" : "Not running")
        if store.linkOwner == account.id { parts.append("gets sign-in links") }
        if store.stale.contains(account.id) {
            parts.append(isRunning ? "updates when reopened" : "updates on next open")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: New / edit form

struct ProfileForm: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let target: FormTarget

    @State private var name = ""
    @State private var colorHex = ProfileForm.palette[0].hex
    @State private var custom = Color.blue
    @State private var loaded = false
    @State private var choices: [BrowserChoice] = [.usual]
    @State private var browserID = BrowserChoice.usual.id
    @State private var confirmQuit = false
    @State private var working = false

    static let palette: [(name: String, hex: String)] = [
        ("Blue", "#2F6FED"), ("Green", "#1F9D55"), ("Purple", "#7C3AED"), ("Pink", "#DB2777"),
        ("Teal", "#0D9488"), ("Amber", "#D48806"), ("Red", "#DC2626"), ("Slate", "#475569"), ("Black", "#1F1F23"),
    ]

    private var editing: Profile? {
        if case .edit(let profile) = target { return profile }
        return nil
    }

    private var problem: String? { store.nameProblem(name, excluding: editing?.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editing == nil ? "New Account" : "Edit Account").font(.title3.weight(.semibold))

            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: IconMaker.preview(hex: colorHex)).resizable().interpolation(.high).frame(width: 84, height: 84)

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Name").font(.subheadline).foregroundStyle(.secondary)
                        TextField("Work", text: $name).textFieldStyle(.roundedBorder).frame(width: 260)
                        Text(name.trimmingCharacters(in: .whitespaces).isEmpty ? "Shown as “Claude Work” in the Dock." : "Shown as “\(Core.displayName(for: name))” in the Dock.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Color").font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            ForEach(ProfileForm.palette, id: \.hex) { swatch in
                                Button {
                                    colorHex = swatch.hex
                                } label: {
                                    Circle().fill(Color(nsColor: NSColor(hex: swatch.hex))).frame(width: 22, height: 22)
                                        .overlay(Circle().strokeBorder(Color.primary, lineWidth: colorHex == swatch.hex ? 2 : 0).padding(-3))
                                }
                                .buttonStyle(.plain)
                                .help(swatch.name)
                                .accessibilityLabel(swatch.name)
                            }
                            ColorPicker("Custom color", selection: $custom, supportsOpacity: false)
                                .labelsHidden()
                                .help("Custom color")
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Open links in").font(.subheadline).foregroundStyle(.secondary)
                Picker("Open links in", selection: $browserID) {
                    ForEach(choices) { choice in
                        Text(choice.label).tag(choice.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 300, alignment: .leading)
                Text(browserHint).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if let problem, !name.isEmpty {
                    Text(problem).font(.footnote).foregroundStyle(.red)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Create Account" : "Save") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil || working)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            choices = Browsers.choices()
            if let editing {
                name = editing.name
                colorHex = editing.colorHex
                custom = Color(nsColor: NSColor(hex: editing.colorHex))
                if let app = editing.browserApp {
                    // Keep a saved browser selectable even if it is no longer installed or its profile is gone.
                    let saved = BrowserChoice(appPath: app, profileDir: editing.browserProfile, label: Browsers.label(for: editing))
                    if !choices.contains(where: { $0.id == saved.id }) { choices.append(saved) }
                    browserID = saved.id
                }
            } else {
                let used = Set(store.profiles.map(\.colorHex))
                colorHex = ProfileForm.palette.first { !used.contains($0.hex) }?.hex ?? ProfileForm.palette[0].hex
            }
        }
        .confirmationDialog("Quit \(Core.displayName(for: editing?.name ?? "")) to save?", isPresented: $confirmQuit) {
            Button("Quit and Save") { quitThenSave() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A new name or color can only be applied while the account is closed. It quits, the change is saved, and it opens again.")
        }
        .onChange(of: custom) { newValue in
            guard loaded else { return }
            colorHex = NSColor(newValue).hexString
        }
    }

    private var browserHint: String {
        if choices.first(where: { $0.id == browserID })?.createsProfile == true {
            let shown = Core.displayName(for: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Work" : name)
            return "Saving opens a new browser profile kept just for “\(shown)”, so you can sign in there as this account. The browser gives it a name like “Person 2”, which you can change in the browser."
        }
        return store.webLinksRouted
            ? "Pick a browser, or a browser profile, that only this account uses. Connector and sign-in pages then open there."
            : "Used once “Open each account's links in its own browser” is turned on in the main window."
    }

    /// The name and color live inside the account's app, so changing them needs it closed.
    private var needsQuit: Bool {
        guard let editing, store.running[editing.id] != nil else { return false }
        return name.trimmingCharacters(in: .whitespacesAndNewlines) != editing.name || colorHex != editing.colorHex
    }

    /// Quits the running account, waits until it is gone, saves, and opens it again.
    private func quitThenSave() {
        guard let editing else { return }
        working = true
        store.quit(.profile(editing))
        Task { @MainActor in
            for _ in 0..<60 where store.running[editing.id] != nil {
                try? await Task.sleep(nanoseconds: 300_000_000)
                store.refresh()
            }
            working = false
            guard store.running[editing.id] == nil else {
                store.errorMessage = "\(Core.displayName(for: editing.name)) did not quit. Quit it yourself, then save again."
                return
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
            submit()
            if let saved = store.profiles.first(where: { $0.id == editing.id }) { store.open(.profile(saved)) }
        }
    }

    private func submit() {
        if needsQuit {
            confirmQuit = true
            return
        }
        let browser = choices.first { $0.id == browserID } ?? .usual
        let ok: Bool
        if let editing {
            ok = store.update(editing, name: name, colorHex: colorHex, browser: browser)
        } else {
            ok = store.create(name: name, colorHex: colorHex, browser: browser)
        }
        if ok { dismiss() }
    }
}
