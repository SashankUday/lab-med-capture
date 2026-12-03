import AppKit
import ApplicationServices
import Carbon
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

private let hotKeyID: UInt32 = 1
private let signature: OSType = 0x4c4d4341
private let center = UNUserNotificationCenter.current()

private func hotKeyHandler(_ call: EventHandlerCallRef?, _ event: EventRef?,
                           _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID), nil,
                                   MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr, id.signature == signature, id.id == hotKeyID else {
        return OSStatus(eventNotHandledErr)
    }
    let app = Unmanaged<CaptureApp>.fromOpaque(context).takeUnretainedValue()
    DispatchQueue.main.async { app.captureSelection() }
    return noErr
}

private struct Capture: Codable {
    let text: String
    var url = ""
    var markup = ""
    var override = false
    var previous_reason = ""
    var already_saved: [String] = []
    var approved_draft: Data?

    func json() throws -> Data {
        var document = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as! [String: Any]
        if let approved_draft {
            document["approved_draft"] = try JSONSerialization.jsonObject(with: approved_draft)
        }
        return try JSONSerialization.data(withJSONObject: document)
    }
}

private struct Result: Decodable {
    let status: String
    let title: String
    let body: String
    var ids: String?
    var override: Bool?
    var details: String?
    var saved: [String]?
    var history_notes: [RunNote]?
    var history_message: String?
}

private struct Pending: Codable {
    let capture: Capture
    let reason: String
    let preview: String?
    let draft: Data?
    let saved: [String]
}

final class CaptureApp: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let queue = DispatchQueue(label: "Lab Med Capture.worker")
    private let state = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Lab Med Capture", isDirectory: true)
    private let worker = Bundle.main.url(forResource: "capture", withExtension: "py")!
    private var statusItem: NSStatusItem?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var copying = false
    private var outstanding = 0
    private lazy var runHistory = RunHistory(state: state)
    private var historyWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        center.delegate = self
        let copy = UNNotificationAction(identifier: "copy", title: "Copy IDs", options: [])
        let override = UNNotificationAction(identifier: "override", title: "Override", options: [])
        let review = UNNotificationAction(identifier: "review", title: "Review Draft", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "saved", actions: [copy], intentIdentifiers: []),
            UNNotificationCategory(identifier: "skipped", actions: [override], intentIdentifiers: []),
            UNNotificationCategory(identifier: "mixed", actions: [copy, override], intentIdentifiers: []),
            UNNotificationCategory(identifier: "review", actions: [review], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert]) { allowed, error in
            if let error { NSLog("Lab Med Capture notifications: %@", error.localizedDescription) }
            if !allowed { NSLog("Lab Med Capture notifications are disabled") }
        }

        if CommandLine.arguments.contains("--sample-banner") {
            notify(Result(status: "added", title: "Sample notification",
                          body: "3.1 Sodium and water balance\nThis sample writes no Anki notes.",
                          ids: "nid:123 cid:456\nnid:123 cid:457"))
            return
        }

        installMenu()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var status = InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &type,
                                         Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status == noErr {
            status = RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(controlKey | optionKey),
                                         EventHotKeyID(signature: signature, id: hotKeyID),
                                         GetApplicationEventTarget(), 0, &hotKey)
        }
        if status != noErr { statusItem?.button?.toolTip = "⌃⌥A is unavailable. Use the menu instead." }
        expirePending()
        if CommandLine.arguments.contains("--show-history") { showHistory() }
    }

    private func installMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "Lab Med Capture")
        item.button?.toolTip = "Lab Med Capture"
        let menu = NSMenu()
        func add(_ title: String, _ selector: Selector, state: NSControl.StateValue = .off) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
            item.state = state
            return item
        }
        _ = add("Use Clipboard…", #selector(clipboardMenu))
        _ = add("Run History…", #selector(showHistory))
        _ = add("Copy Last IDs", #selector(copyLastIDs))
        _ = add("Send Sample Notification", #selector(sampleNotification))
        menu.addItem(.separator())
        _ = add("Enable Selection Capture…", #selector(enableAccessibility))
        _ = add("Include Safari and Chrome URLs", #selector(toggleURLs),
                state: UserDefaults.standard.bool(forKey: "CaptureBrowserURL") ? .on : .off)
        menu.addItem(.separator())
        _ = add("Quit Lab Med Capture", #selector(quit))
        item.menu = menu
        statusItem = item
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard outstanding == 0 else {
            showAlert("A capture is still running", "Wait for its result before quitting.")
            return .terminateCancel
        }
        return .terminateNow
    }

    @objc private func showHistory() {
        if historyWindow == nil {
            let view = RunHistoryView(history: runHistory) { [weak self] ids in self?.copyIDs(ids) }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 830, height: 560),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Lab Med Run History"
            window.contentViewController = NSHostingController(rootView: view)
            window.minSize = NSSize(width: 620, height: 360)
            window.isReleasedWhenClosed = false
            window.center()
            historyWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        historyWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleURLs(_ item: NSMenuItem) {
        let enabled = item.state != .on
        UserDefaults.standard.set(enabled, forKey: "CaptureBrowserURL")
        item.state = enabled ? .on : .off
    }

    @objc private func enableAccessibility() {
        if AXIsProcessTrusted() {
            showAlert("Selection capture is enabled", "Select text and press ⌃⌥A.")
        } else {
            showSelectionPermissionHelp()
        }
    }

    private func showSelectionPermissionHelp() {
        let alert = NSAlert()
        alert.messageText = "Selection capture needs Accessibility access"
        alert.informativeText = "Turn on Lab Med Capture under Privacy & Security → Accessibility (also called Device Control and Data Access). If it already looks enabled after an update, remove the old entry and add the installed app again. Then quit and reopen Lab Med Capture."
        alert.addButton(withTitle: "Request Access…")
        alert.addButton(withTitle: "Cancel")
        present(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
    }

    @objc private func sampleNotification() {
        notify(Result(status: "added", title: "Sample notification",
                      body: "3.1 Sodium and water balance\nSample card preview. No Anki note was added.",
                      ids: "nid:123 cid:456\nnid:123 cid:457"))
    }

    private func frontApp() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let identifier = app.bundleIdentifier,
              identifier != Bundle.main.bundleIdentifier else { return nil }
        return app
    }

    private func isAnki(_ app: NSRunningApplication?) -> Bool {
        app?.bundleIdentifier?.lowercased().hasPrefix("net.ankiweb.anki") == true
            || app?.bundleURL?.lastPathComponent.lowercased() == "anki.app"
    }

    @objc private func clipboardMenu() { offerClipboard(app: frontApp()) }

    @objc private func copyLastIDs() {
        if let ids = try? String(contentsOf: state.appendingPathComponent("last-ids.txt"), encoding: .utf8) {
            copyIDs(ids)
        } else {
            showAlert("No IDs to copy yet", "Run a capture and wait for the save notification.")
        }
    }

    func captureSelection() {
        guard !copying, NSApp.modalWindow == nil else { return }
        let app = frontApp()
        guard !isAnki(app) else { return }
        guard let app else {
            offerClipboard(app: app)
            return
        }
        guard AXIsProcessTrusted() else {
            showSelectionPermissionHelp()
            return
        }
        copying = true
        let pasteboard = NSPasteboard.general
        let original = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        let originalCount = pasteboard.changeCount
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            copying = false
            offerClipboard(app: app)
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(app.processIdentifier)
        up.postToPid(app.processIdentifier)
        checkCopy(original: original, count: originalCount, app: app, remaining: 18)
    }

    private func checkCopy(original: [[(NSPasteboard.PasteboardType, Data)]],
                           count: Int, app: NSRunningApplication, remaining: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            let clipboard = NSPasteboard.general
            let newCount = clipboard.changeCount
            if newCount == count, remaining > 0 {
                checkCopy(original: original, count: count, app: app, remaining: remaining - 1)
                return
            }
            copying = false
            guard newCount != count else {
                offerClipboard(app: app)
                return
            }
            let text = clipboard.string(forType: .string)
            let markup = clipboard.string(forType: .html) ?? ""
            let url = sourceURL(in: markup)
            if clipboard.changeCount == newCount {
                let restored: [NSPasteboardItem] = original.compactMap { data in
                    guard !data.isEmpty else { return nil }
                    let item = NSPasteboardItem()
                    for (type, value) in data { item.setData(value, forType: type) }
                    return item
                }
                clipboard.clearContents()
                if !restored.isEmpty { clipboard.writeObjects(restored) }
            }
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                offerClipboard(app: app)
                return
            }
            enqueue(Capture(text: text, url: url ?? "", markup: String(markup.prefix(65_000))), app: app)
        }
    }

    private func sourceURL(in html: String) -> String? {
        if let match = html.range(of: #"(?im)^SourceURL:\s*https?://[^\r\n]+"#, options: .regularExpression) {
            return String(html[match].dropFirst("SourceURL:".count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private func offerClipboard(app: NSRunningApplication?) {
        guard !isAnki(app) else { return }
        let clipboard = NSPasteboard.general
        guard let text = clipboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showAlert("No text to capture", "Select text in Safari or copy it first, then try again.")
            return
        }
        let markup = clipboard.string(forType: .html) ?? ""
        let url = sourceURL(in: markup)
        let alert = NSAlert()
        alert.messageText = "Use clipboard text?"
        alert.informativeText = "Review this text before sending it to Codex."
        alert.accessoryView = textView(text)
        alert.addButton(withTitle: "Use Clipboard")
        alert.addButton(withTitle: "Cancel")
        present(alert) { [self] response in
            if response == .alertFirstButtonReturn {
                enqueue(Capture(text: text, url: url ?? "", markup: String(markup.prefix(65_000))))
            }
        }
    }

    private func textView(_ text: String) -> NSScrollView {
        let area = NSScrollView(frame: NSRect(x: 0, y: 0, width: 425, height: 145))
        area.borderType = .bezelBorder
        area.hasVerticalScroller = true
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 404, height: 145))
        view.autoresizingMask = [.width]
        view.isEditable = false
        view.isSelectable = true
        view.font = .systemFont(ofSize: 13)
        view.string = String(text.prefix(30_001))
        area.documentView = view
        return area
    }

    private func present(_ alert: NSAlert, completion: (NSApplication.ModalResponse) -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        completion(alert.runModal())
    }

    private func showAlert(_ title: String, _ body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.addButton(withTitle: "OK")
        present(alert) { _ in }
    }

    private func runWorker(_ arguments: [String], input: Data? = nil) throws -> Data {
        let task = Process()
        let python = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) ?? "/usr/bin/python3"
        task.executableURL = URL(fileURLWithPath: python)
        task.arguments = [worker.path] + arguments
        task.environment = ProcessInfo.processInfo.environment.merging([
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        ]) { _, new in new }
        let inputPipe = Pipe()
        let output = Pipe()
        task.standardInput = inputPipe
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        do {
            if let input { try inputPipe.fileHandleForWriting.write(contentsOf: input) }
            try inputPipe.fileHandleForWriting.close()
        } catch {
            task.terminate()
            throw error
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw NSError(domain: "Lab Med Capture worker", code: Int(task.terminationStatus))
        }
        return data
    }

    private func enqueue(_ capture: Capture, app: NSRunningApplication? = nil) {
        outstanding += 1
        statusItem?.button?.contentTintColor = .systemBlue
        let entry = CaptureRun(id: UUID(), started: Date(),
                               kind: capture.approved_draft != nil ? "Approved draft" : capture.override ? "Override" : "Capture",
                               input: capture.text, source: historySource(capture.url))
        runHistory.record(entry)
        let bundle = app?.bundleIdentifier ?? ""
        let browserURL = capture.url.isEmpty && ["com.apple.Safari", "com.google.Chrome"].contains(bundle)
            && UserDefaults.standard.bool(forKey: "CaptureBrowserURL")
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == app?.processIdentifier
        let metadata = DispatchGroup()
        let source = URLLookup()
        if browserURL {
            metadata.enter()
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                defer { metadata.leave() }
                if let data = try? runWorker(["--browser-url", bundle]) {
                    source.value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        queue.async { [self] in
            defer {
                DispatchQueue.main.async { [self] in
                    outstanding -= 1
                    if outstanding == 0 { statusItem?.button?.contentTintColor = nil }
                }
            }
            metadata.wait()
            var capture = capture
            if capture.url.isEmpty { capture.url = source.value }
            var run = entry
            run.source = historySource(capture.url)
            run.status = "running"
            run.title = "Capture running"
            DispatchQueue.main.async { [self, run] in runHistory.record(run) }
            do {
                expirePending()
                let data = try runWorker([], input: capture.json())
                let result = try JSONDecoder().decode(Result.self, from: data)
                run.status = result.status
                run.title = result.title
                run.message = result.history_message ?? result.body
                run.notes = result.history_notes ?? []
                run.ids = result.ids ?? ""
                var pendingID: String?
                if result.override == true || result.status == "review" {
                    do {
                        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                        let draft = try raw?["draft"].map { try JSONSerialization.data(withJSONObject: $0) }
                        let pending = Pending(capture: capture, reason: result.body, preview: result.details,
                                              draft: draft, saved: result.saved ?? [])
                        let id = UUID().uuidString
                        try makeStateDirectory()
                        let file = state.appendingPathComponent(id + ".json")
                        try JSONEncoder().encode(pending).write(to: file, options: .atomic)
                        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                        pendingID = id
                    } catch {
                        run.message += "\nThe notification action couldn’t be stored."
                    }
                }
                if let ids = result.ids, !ids.isEmpty {
                    try? makeStateDirectory()
                    try? ids.write(to: state.appendingPathComponent("last-ids.txt"), atomically: true, encoding: .utf8)
                }
                DispatchQueue.main.async { [self, pendingID, run] in
                    runHistory.record(run)
                    notify(result, pendingID: pendingID)
                }
            } catch {
                run.status = "error"
                run.title = "Lab Med capture stopped"
                run.message = "Couldn’t process the capture. \(error.localizedDescription)"
                DispatchQueue.main.async { [self, run] in
                    runHistory.record(run)
                    notify(Result(status: run.status, title: run.title, body: run.message))
                }
            }
        }
    }

    private func historySource(_ value: String) -> String {
        guard var url = URLComponents(string: value), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), url.host != nil, url.user == nil else { return "" }
        url.query = nil
        url.fragment = nil
        return url.string ?? ""
    }

    private final class URLLookup: @unchecked Sendable {
        // Written before the group leaves and read only after the wait returns.
        var value = ""
    }

    private func makeStateDirectory() throws {
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func expirePending() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: state,
              includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files where file.pathExtension == "json"
            && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(date) > 7 * 86_400 {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func notify(_ result: Result, pendingID: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = result.title
        content.body = String(result.body.prefix(500))
        let ids = result.ids ?? ""
        let canOverride = result.override == true && pendingID != nil
        content.userInfo = ["ids": ids, "pending": pendingID ?? "", "title": result.title,
                            "body": result.body, "override": canOverride, "review": result.status == "review"]
        if result.status == "review" {
            content.categoryIdentifier = "review"
        } else if !ids.isEmpty {
            content.categoryIdentifier = canOverride ? "mixed" : "saved"
        } else if canOverride {
            content.categoryIdentifier = "skipped"
        }
        center.getNotificationSettings { [self] settings in
            if settings.authorizationStatus == .denied {
                DispatchQueue.main.async { [self] in showResult(content.userInfo) }
                return
            }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
                if let error { NSLog("Lab Med Capture notification delivery: %@", error.localizedDescription) }
            }
        }
    }

    private func copyIDs(_ ids: String) {
        guard !ids.isEmpty else { return }
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.setString(ids, forType: .string)
    }

    private func showResult(_ data: [AnyHashable: Any]) {
        let alert = NSAlert()
        alert.messageText = data["title"] as? String ?? "Lab Med Capture"
        alert.accessoryView = textView(data["body"] as? String ?? "")
        var actions: [String] = []
        if data["review"] as? Bool == true {
            alert.addButton(withTitle: "Review Draft")
            actions.append("review")
        }
        if let ids = data["ids"] as? String, !ids.isEmpty {
            alert.addButton(withTitle: "Copy IDs")
            actions.append("copy")
        }
        if data["override"] as? Bool == true {
            alert.addButton(withTitle: "Override")
            actions.append("override")
        }
        alert.addButton(withTitle: "Close").keyEquivalent = "\u{1b}"
        present(alert) { [self] response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if actions.indices.contains(index) { handle(actions[index], data: data) }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping () -> Void) {
        let data = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        DispatchQueue.main.async { [self] in handle(action, data: data) }
        completion()
    }

    private func handle(_ action: String, data: [AnyHashable: Any]) {
        let ids = data["ids"] as? String ?? ""
        if action == "copy" { copyIDs(ids); return }
        if action == UNNotificationDefaultActionIdentifier { showResult(data); return }
        let id = data["pending"] as? String ?? ""
        guard ["override", "review"].contains(action),
              UUID(uuidString: id) != nil else { return }
        expirePending()
        let path = state.appendingPathComponent(id + ".json")
        guard let data = try? Data(contentsOf: path),
              let pending = try? JSONDecoder().decode(Pending.self, from: data) else {
            showAlert("Capture draft is no longer available", "Select the text again to start a new capture.")
            return
        }
        var capture = pending.capture
        if action == "override" {
            capture.override = true
            capture.previous_reason = pending.reason
            capture.already_saved = pending.saved
            capture.approved_draft = nil
            try? FileManager.default.removeItem(at: path)
            enqueue(capture)
        } else if let draft = pending.draft, let preview = pending.preview {
            let alert = NSAlert()
            alert.messageText = "Review Lab Med draft"
            alert.informativeText = pending.reason
            alert.accessoryView = textView(preview)
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            present(alert) { [self] response in
                if response == .alertFirstButtonReturn {
                    capture.approved_draft = draft
                    try? FileManager.default.removeItem(at: path)
                    enqueue(capture)
                }
            }
        }
    }
}

@main
enum LabMedCapture {
    static func main() {
        let app = NSApplication.shared
        let delegate = CaptureApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
