// CodeFiller: watches for the macOS "Enable Password AutoFill" code dialog,
// reads the 6 digit code with Vision OCR, and types it into the browser
// extension popup. Everything stays local. Requires macOS 14+.
//
// Modes:
//   CodeFiller              menu bar app (normal use)
//   CodeFiller --list       print every on-screen window's owner and exit
//   CodeFiller --test IMG   OCR an image file, print the text and code, exit
//   CodeFiller --ax         show which browser window/code box would be clicked
//   CodeFiller --background start without opening the settings window

import Cocoa
import ScreenCaptureKit
import Vision
import SwiftUI
import Combine
import ServiceManagement

// MARK: Config

/// Substrings (case insensitive) matched against the owning app's name or
/// bundle id of the code dialog. The dialog belongs to
/// com.apple.PasswordManagerBrowserExtensionHelper, which "password" matches.
let ownerHints = ["password", "autofill", "keychain"]

/// Phrase that must appear in the OCR text so we only act on the right dialog.
let requiredPhrase = "verification code"

/// Browsers whose extension popup can get the code (bundle ids, comma separated in defaults).
var browserBundleIDs: [String] {
    (UserDefaults.standard.string(forKey: "browsers") ?? "com.ardia.browser")
        .split(separator: ",").map(String.init).filter { !$0.isEmpty }
}

/// Click "Done" on Apple's dialog after typing the code.
var pressDoneAfterFill: Bool { UserDefaults.standard.bool(forKey: "pressDone") }

/// Watching can be paused from the settings window.
var watchingEnabled: Bool { UserDefaults.standard.bool(forKey: "enabled") }

/// How often to check the (cheap) window list for a new dialog.
let pollInterval: TimeInterval = 0.25

// MARK: Logging

/// Appends to ~/Library/Logs/CodeFiller.log (and stdout).
func log(_ msg: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
    print(msg)
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/CodeFiller.log")
    // Start over once it passes 512 KB.
    if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 512_000 {
        try? FileManager.default.removeItem(at: url)
    }
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.data(using: .utf8)!.write(to: url)
    }
}

// MARK: OCR + parsing (shared with --test)

func ocr(_ img: CGImage) -> String {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: img).perform([req])
    let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    return lines.joined(separator: "\n")
}

/// Matches "499 645" or "499645", but not longer digit runs.
func extractCode(_ text: String) -> String? {
    let pattern = #"(?<!\d)(\d{3})\s?(\d{3})(?!\d)"#
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
          let a = Range(m.range(at: 1), in: text),
          let b = Range(m.range(at: 2), in: text) else { return nil }
    return String(text[a]) + String(text[b])
}

// MARK: Watcher

/// Polls the window list (cheap, no screenshots) and only runs OCR when a
/// new window from the password helper appears.
@MainActor
final class Watcher {
    private var seen = Set<CGWindowID>()
    private var lastCode: String?
    private var lastFire = Date.distantPast
    private var busy = false
    let listMode: Bool

    init(listMode: Bool) { self.listMode = listMode }

    private var timer: Timer?
    /// The selected browser that was most recently in front.
    private var lastBrowser: String?

    /// The dialog only shows up while you're using the browser, so the window
    /// list is polled only while the browser or Apple's helper is frontmost.
    /// Any other time there's no timer at all, so the app sits at 0% CPU.
    func start() {
        if listMode {
            Task { await self.listAll() }
            return
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidWakeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { self.updatePolling() }
            }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { self.setPolling(false) }
            }
        }
        updatePolling()
    }

    private func updatePolling() {
        let front = NSWorkspace.shared.frontmostApplication
        let id = (front?.bundleIdentifier ?? "").lowercased()
        let name = (front?.localizedName ?? "").lowercased()
        let isBrowser = browserBundleIDs.contains { $0.lowercased() == id }
        if isBrowser { lastBrowser = front?.bundleIdentifier }
        let relevant = isBrowser || ownerHints.contains { id.contains($0) || name.contains($0) }
        setPolling(relevant && watchingEnabled)
    }

    private func setPolling(_ on: Bool) {
        if on != (timer != nil) { log("watching \(on ? "on" : "off")") }
        if on, timer == nil {
            let t = Timer(timeInterval: pollInterval, repeats: true) { _ in
                Task { @MainActor in await self.tick() }
            }
            t.tolerance = 0.1   // let macOS batch wakeups
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !on, let t = timer {
            t.invalidate()
            timer = nil
            seen.removeAll()
        }
    }

    /// Settings changed (e.g. watching toggled or browser switched).
    func settingsChanged() { updatePolling() }

    private func listAll() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            for w in content.windows {
                let name = w.owningApplication?.applicationName ?? ""
                let bundle = w.owningApplication?.bundleIdentifier ?? ""
                print("owner=\(name) bundle=\(bundle) title=\(w.title ?? "") frame=\(w.frame)")
            }
            print("----"); exit(0)
        } catch {
            print("Screen Recording permission missing or denied: \(error)"); exit(1)
        }
    }

    private func tick() async {
        guard !busy, watchingEnabled else { return }
        let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]]) ?? []

        var present = Set<CGWindowID>()
        var fresh: [(CGWindowID, pid_t)] = []
        for w in info {
            let owner = (w[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            guard ownerHints.contains(where: { owner.contains($0) }) else { continue }
            guard let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  (b["Width"] ?? 0) > 150, (b["Height"] ?? 0) > 80 else { continue }
            present.insert(id)
            if !seen.contains(id) { fresh.append((id, pid)) }
        }
        seen = present
        guard let (id, pid) = fresh.first else { return }
        log("new helper window \(id) appeared")

        busy = true
        defer { busy = false }
        // The dialog may still be animating in, so retry OCR a few times.
        for _ in 0..<8 {
            if let code = await readCode(windowID: id) {
                if code == lastCode && Date().timeIntervalSince(lastFire) < 30 { return }
                lastCode = code
                lastFire = Date()
                log("found a code, filling")
                let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
                UserDefaults.standard.set("Filled a code at \(stamp)", forKey: "lastEvent")
                await fill(code, dialogPID: pid)
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        log("helper window \(id) had no code in it")
    }

    private func readCode(windowID: CGWindowID) async -> String? {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            log("can't capture screen (Screen Recording permission?): \(error.localizedDescription)")
            return nil
        }
        guard let w = content.windows.first(where: { $0.windowID == windowID }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let cfg = SCStreamConfiguration()
        cfg.width = Int(w.frame.width * 2)
        cfg.height = Int(w.frame.height * 2)
        cfg.showsCursor = false
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else { return nil }
        let text = ocr(img)
        guard text.lowercased().contains(requiredPhrase) else {
            log("helper window text didn't match: \(text.prefix(120).replacingOccurrences(of: "\n", with: " | "))")
            return nil
        }
        return extractCode(text)
    }

    private func fill(_ code: String, dialogPID: pid_t) async {
        // Try the browser you were just using first, then the other selected ones.
        var ids = browserBundleIDs
        if let last = lastBrowser, let i = ids.firstIndex(of: last) { ids.insert(ids.remove(at: i), at: 0) }
        let running = ids.compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
        guard !running.isEmpty else { log("none of the selected browsers are running"); return }

        // The popup can take a moment to show its boxes, so look a few times.
        var found: (app: NSRunningApplication, boxes: [AXUIElement])?
        for _ in 0..<6 where found == nil {
            for app in running {
                if let boxes = findCodeBoxes(pid: app.processIdentifier) { found = (app, boxes); break }
            }
            if found == nil { try? await Task.sleep(nanoseconds: 300_000_000) }
        }
        // Never type blind: Apple's dialog or a web page would get the digits.
        guard let (app, boxes) = found else {
            log("couldn't find the six code boxes in the extension popup; not typing")
            return
        }
        log("found code boxes in \(app.localizedName ?? "browser") at \(axFrame(boxes[0]).map { "\(Int($0.minX)),\(Int($0.minY))" } ?? "?")")

        // Bring the browser and its popup to the front. Apple's dialog holds
        // focus, and plain activate() is often ignored on recent macOS.
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        app.activate()
        if let win = axAttr(boxes[0], kAXWindowAttribute) {
            let w = win as! AXUIElement
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        try? await Task.sleep(nanoseconds: 250_000_000)

        focusAndClick(boxes[0])
        try? await Task.sleep(nanoseconds: 150_000_000)
        typeDigits(code)
        try? await Task.sleep(nanoseconds: 200_000_000)

        // If the popup didn't move focus between boxes, fill each box itself.
        if filledCount(boxes) < boxes.count {
            log("only \(filledCount(boxes))/\(boxes.count) boxes filled, typing box by box")
            for (box, digit) in zip(boxes, code) {
                focusAndClick(box)
                usleep(80_000)
                typeDigits(String(digit))
            }
        }
        log("filled \(filledCount(boxes))/\(boxes.count) boxes")

        if pressDoneAfterFill {
            try? await Task.sleep(nanoseconds: 500_000_000)
            pressButton(titled: "Done", pid: dialogPID)
        }
    }
}

// MARK: Accessibility

func axAttr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}

func axChildren(_ el: AXUIElement) -> [AXUIElement] {
    (axAttr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func axFrame(_ el: AXUIElement) -> CGRect? {
    guard let p = axAttr(el, kAXPositionAttribute), let s = axAttr(el, kAXSizeAttribute) else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &pt)
    AXValueGetValue(s as! AXValue, .cgSize, &sz)
    return CGRect(origin: pt, size: sz)
}

/// Collects text fields under `el` (depth first, capped so huge pages stay fast).
func collectTextFields(_ el: AXUIElement, into out: inout [AXUIElement], budget: inout Int, depth: Int = 0) {
    guard budget > 0, depth < 40 else { return }
    budget -= 1
    if let role = axAttr(el, kAXRoleAttribute) as? String, role == kAXTextFieldRole as String {
        out.append(el)
    }
    for c in axChildren(el) { collectTextFields(c, into: &out, budget: &budget, depth: depth + 1) }
}

/// Finds the extension's code entry: six small text fields side by side.
/// Looking for that exact shape keeps it away from web page inputs.
/// Returns the boxes left to right.
func findCodeBoxes(pid: pid_t, verbose: Bool = false) -> [AXUIElement]? {
    let app = AXUIElementCreateApplication(pid)
    // Chromium only builds its web content AX tree when asked.
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)

    for win in (axAttr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        var fields: [AXUIElement] = []
        var budget = 4000
        collectTextFields(win, into: &fields, budget: &budget)
        let boxes = fields.compactMap { f -> (AXUIElement, CGRect)? in
            guard let r = axFrame(f), r.width > 0, r.width < 90, r.height < 90 else { return nil }
            return (f, r)
        }
        if verbose {
            print("window title=\(axAttr(win, kAXTitleAttribute) as? String ?? "") frame=\(axFrame(win) ?? .zero) textFields=\(fields.count) small=\(boxes.count)")
        }
        // Group the small fields into rows by their vertical center.
        var rows: [[(AXUIElement, CGRect)]] = []
        for b in boxes {
            if let i = rows.firstIndex(where: { abs($0[0].1.midY - b.1.midY) < 6 }) { rows[i].append(b) } else { rows.append([b]) }
        }
        for row in rows where row.count >= 6 {
            let sorted = row.sorted { $0.1.minX < $1.1.minX }
            // Same size and close together, like the six digit boxes.
            let first = sorted[0].1
            let six = Array(sorted.prefix(6))
            let sameSize = six.allSatisfy { abs($0.1.width - first.width) < 4 && abs($0.1.height - first.height) < 4 }
            let span = six[5].1.maxX - six[0].1.minX
            if sameSize && span < first.width * 10 { return six.map { $0.0 } }
        }
    }
    return nil
}

/// How many of the boxes have something in them.
func filledCount(_ boxes: [AXUIElement]) -> Int {
    boxes.filter { !((axAttr($0, kAXValueAttribute) as? String) ?? "").isEmpty }.count
}

/// Focuses the element and clicks its center, then puts the mouse back.
func focusAndClick(_ el: AXUIElement) {
    AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    guard let f = axFrame(el) else { return }
    let target = CGPoint(x: f.midX, y: f.midY)
    let original = CGEvent(source: nil)?.location ?? target
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: target, mouseButton: .left)?.post(tap: .cghidEventTap)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: target, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(50_000)
    CGWarpMouseCursorPosition(original)
}

func pressButton(titled title: String, pid: pid_t) {
    func walk(_ el: AXUIElement, _ depth: Int) -> Bool {
        if depth > 15 { return false }
        if axAttr(el, kAXRoleAttribute) as? String == kAXButtonRole as String,
           axAttr(el, kAXTitleAttribute) as? String == title {
            AXUIElementPerformAction(el, kAXPressAction as CFString)
            return true
        }
        return axChildren(el).contains { walk($0, depth + 1) }
    }
    _ = walk(AXUIElementCreateApplication(pid), 0)
}

// MARK: Keyboard

/// Types each character as a real key press. The character is attached to the
/// event directly, so it works with any keyboard layout.
func typeDigits(_ s: String) {
    let src = CGEventSource(stateID: .hidSystemState)
    for ch in s {
        let utf16 = Array(String(ch).utf16)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
            e?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
            e?.post(tap: .cghidEventTap)
        }
        usleep(50_000)
    }
}

// MARK: --ax mode: show what the AX search sees in the browser

if CommandLine.arguments.contains("--ax") {
    guard AXIsProcessTrusted() else { print("Accessibility permission missing"); exit(1) }
    for id in browserBundleIDs {
        guard let b = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else {
            print("\(id): not running"); continue
        }
        print("\(id):")
        if let boxes = findCodeBoxes(pid: b.processIdentifier, verbose: true) {
            print("  code boxes found, first at \(axFrame(boxes[0]) ?? .zero)")
        } else {
            print("  no row of six code boxes (open the extension popup first)")
        }
    }
    exit(0)
}

// MARK: --test mode

if let i = CommandLine.arguments.firstIndex(of: "--test") {
    guard i + 1 < CommandLine.arguments.count,
          let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[i + 1]) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        print("usage: CodeFiller --test <image>"); exit(2)
    }
    let text = ocr(img)
    print("OCR text:\n\(text)\n")
    print("has phrase: \(text.lowercased().contains(requiredPhrase))")
    print("code: \(extractCode(text) ?? "none")")
    exit(0)
}

// MARK: Settings window

/// Live state for the settings window. (Plain ObservableObject instead of
/// @State, which needs a macro plugin the command line tools don't ship.)
final class LiveStatus: ObservableObject {
    @Published var screenOK = CGPreflightScreenCaptureAccess()
    @Published var axOK = AXIsProcessTrusted()
    @Published var loginOn = SMAppService.mainApp.status == .enabled
    @Published var loginError: String?
}

struct SettingsView: View {
    @AppStorage("enabled") private var enabled = true
    @AppStorage("browsers") private var browsersCSV = "com.ardia.browser"
    @AppStorage("pressDone") private var pressDone = false
    @AppStorage("showInMenuBar") private var showInMenuBar = true
    @AppStorage("lastEvent") private var lastEvent = "Nothing filled yet"
    @StateObject private var status = LiveStatus()

    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Installed apps that open web links, plus anything already selected.
    private let browsers: [(id: String, name: String)] = {
        var list: [(id: String, name: String)] = NSWorkspace.shared
            .urlsForApplications(toOpen: URL(string: "https://example.com")!)
            .compactMap { url in
                guard let id = Bundle(url: url)?.bundleIdentifier else { return nil }
                return (id, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
            }
        for id in browserBundleIDs where !list.contains(where: { $0.id == id }) { list.append((id, id)) }
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }()

    private func selected(_ id: String) -> Binding<Bool> {
        Binding(
            get: { browsersCSV.split(separator: ",").contains { $0 == id } },
            set: { on in
                var ids = browsersCSV.split(separator: ",").map(String.init).filter { $0 != id }
                if on { ids.append(id) }
                browsersCSV = ids.joined(separator: ",")
            })
    }

    var body: some View {
        Form {
            Section("Permissions") {
                permissionRow("Screen Recording", ok: status.screenOK, pane: "Privacy_ScreenCapture")
                permissionRow("Accessibility", ok: status.axOK, pane: "Privacy_Accessibility")
                if !status.screenOK {
                    HStack {
                        Text("Screen Recording takes effect after a relaunch.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Relaunch") { relaunch() }
                    }
                }
            }
            Section("Autofill") {
                Toggle("Watch for the verification code dialog", isOn: $enabled)
                Toggle("Click Done on Apple's dialog after filling", isOn: $pressDone)
                LabeledContent("Last activity", value: lastEvent)
            }
            Section("Browsers to fill") {
                ForEach(browsers, id: \.id) { b in
                    Toggle(b.name, isOn: selected(b.id))
                }
            }
            Section("App") {
                Toggle("Show in menu bar", isOn: $showInMenuBar)
                if !showInMenuBar {
                    Text("To get back here, open CodeFiller again from Applications or Spotlight.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Open at login", isOn: Binding(get: { status.loginOn }, set: setLogin))
                if let err = status.loginError { Text(err).font(.caption).foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button("Quit CodeFiller") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize()
        .onReceive(refresh) { _ in
            status.screenOK = CGPreflightScreenCaptureAccess()
            status.axOK = AXIsProcessTrusted()
        }
    }

    private func permissionRow(_ name: String, ok: Bool, pane: String) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? .green : .red)
            Text(name)
            Spacer()
            if !ok {
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }
            }
        }
    }

    private func relaunch() {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            status.loginError = nil
        } catch {
            status.loginError = error.localizedDescription
        }
        status.loginOn = SMAppService.mainApp.status == .enabled
    }
}

// MARK: App

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var statusItem: NSStatusItem?
    var watcher: Watcher?
    var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ note: Notification) {
        let listMode = CommandLine.arguments.contains("--list")
        UserDefaults.standard.register(defaults: ["enabled": true, "showInMenuBar": true])
        log("started; screenRecording=\(CGPreflightScreenCaptureAccess()) accessibility=\(AXIsProcessTrusted())")

        // Ask for both permissions up front.
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        if !listMode {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)

            updateMenuBarItem()
            NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.updateMenuBarItem()
                MainActor.assumeIsolated { self?.watcher?.settingsChanged() }
            }
            // Don't pop the window when started at login.
            if !launchedAtLogin() && !CommandLine.arguments.contains("--background") { showSettings() }
        }

        MainActor.assumeIsolated {
            let w = Watcher(listMode: listMode)
            w.start()
            watcher = w
        }
    }

    /// Opening the app again (Finder, Spotlight, `open`) shows settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    /// Free the settings view when closed so nothing runs in the background.
    func windowWillClose(_ notification: Notification) {
        settingsWindow = nil
    }

    private func launchedAtLogin() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    private func updateMenuBarItem() {
        let show = UserDefaults.standard.bool(forKey: "showInMenuBar")
        if show, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            // Template key symbol so it matches other menu bar icons.
            item.button?.image = NSImage(systemSymbolName: "key.fill", accessibilityDescription: "CodeFiller")
            let menu = NSMenu()
            let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
            settings.target = self
            menu.addItem(settings)
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
            item.menu = menu
            statusItem = item
        } else if !show, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "CodeFiller"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
