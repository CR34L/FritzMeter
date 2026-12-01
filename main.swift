// FritzMeter — live FRITZ!Box internet upload/download rate in the macOS menu bar.
//
// Without credentials it reads the router's UPnP IGD status (no login, needs
// "Statusinformationen über UPnP übertragen" enabled on the box). With a
// username/password it uses TR-064 with HTTP digest auth instead.

import Cocoa
import Security
import ServiceManagement
import UserNotifications

// MARK: - Settings

enum Settings {
    static let d = UserDefaults.standard
    static var host: String {
        get { d.string(forKey: "host").flatMap { $0.isEmpty ? nil : $0 } ?? "fritz.box" }
        set { d.set(newValue, forKey: "host") }
    }
    static var username: String {
        get { d.string(forKey: "username") ?? "" }
        set { d.set(newValue, forKey: "username") }
    }
    static var interval: Double {
        get { let v = d.double(forKey: "interval"); return v > 0 ? v : 2 }
        set { d.set(newValue, forKey: "interval") }
    }
    static var password: String {
        get { Keychain.read() ?? "" }
        set { newValue.isEmpty ? Keychain.delete() : Keychain.write(newValue) }
    }
    static var useAuth: Bool { !username.isEmpty || !password.isEmpty }

    /// "mbit" (Mbit/s) or "mbyte" (MB/s)
    static var unit: String {
        get { d.string(forKey: "unit") ?? "mbit" }
        set { d.set(newValue, forKey: "unit") }
    }
    static let defaultColors: [String: NSColor] = ["downColor": .systemBlue, "upColor": .systemOrange,
                                                   "alertColor": .systemRed]
    static func color(_ key: String) -> NSColor {
        if let data = d.data(forKey: key),
           let c = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) { return c }
        return defaultColors[key]!
    }
    static func setColor(_ c: NSColor, _ key: String) {
        d.set(try? NSKeyedArchiver.archivedData(withRootObject: c, requiringSecureCoding: true), forKey: key)
    }
    static func resetColors() { for k in defaultColors.keys { d.removeObject(forKey: k) } }

    // Alerts. Thresholds are stored in bytes per second, independent of the display unit.
    static var downAlertOn: Bool { get { d.bool(forKey: "downAlertOn") } set { d.set(newValue, forKey: "downAlertOn") } }
    static var upAlertOn: Bool { get { d.bool(forKey: "upAlertOn") } set { d.set(newValue, forKey: "upAlertOn") } }
    static var downAlertBytes: Double {
        get { let v = d.double(forKey: "downAlertBytes"); return v > 0 ? v : 50_000_000 / 8 }
        set { d.set(newValue, forKey: "downAlertBytes") }
    }
    static var upAlertBytes: Double {
        get { let v = d.double(forKey: "upAlertBytes"); return v > 0 ? v : 20_000_000 / 8 }
        set { d.set(newValue, forKey: "upAlertBytes") }
    }
    /// How long the rate must stay above the threshold before notifying.
    static var alertAfter: Double {
        get { d.object(forKey: "alertAfter") == nil ? 10 : d.double(forKey: "alertAfter") }
        set { d.set(newValue, forKey: "alertAfter") }
    }
}

enum Keychain {
    static let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                      kSecAttrService as String: "FritzMeter",
                                      kSecAttrAccount as String: "fritzbox"]
    static func read() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ value: String) {
        delete()
        var q = base
        q[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
    static func delete() { SecItemDelete(base as CFDictionary) }
}

// MARK: - FRITZ!Box client

struct Rates { var down: Double; var up: Double }          // bytes per second
enum FetchError: Error { case unreachable, loginFailed, upnpDisabled, badResponse, warmingUp }

final class FritzClient: NSObject, URLSessionTaskDelegate {
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 3
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()
    let host: String, username: String, password: String

    init(host: String, username: String, password: String) {
        self.host = host; self.username = username; self.password = password
    }

    var useAuth: Bool { !username.isEmpty || !password.isEmpty }

    /// The session retains its delegate (self), so it must be invalidated to free the client.
    func invalidate() { session.finishTasksAndInvalidate() }

    struct Endpoint { let path: String; let service: String }
    /// UPnP IGD status: no login, has live rates (GetAddonInfos). Can be disabled on the box.
    static let igd = Endpoint(path: "/igdupnp/control/WANCommonIFC1",
                              service: "urn:schemas-upnp-org:service:WANCommonInterfaceConfig:1")
    /// TR-064: needs login, only has byte counters, so rates are computed from deltas.
    static let tr064 = Endpoint(path: "/upnp/control/wancommonifconfig1",
                                service: "urn:dslforum-org:service:WANCommonInterfaceConfig:1")

    func call(_ ep: Endpoint, _ action: String, _ done: @escaping (Result<[String: String], FetchError>) -> Void) {
        guard let url = URL(string: "http://\(host):49000\(ep.path)") else { return done(.failure(.unreachable)) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\(ep.service)#\(action)", forHTTPHeaderField: "SoapAction")
        req.httpBody = Data("""
            <?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
            s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>\
            <u:\(action) xmlns:u="\(ep.service)"/></s:Body></s:Envelope>
            """.utf8)
        session.dataTask(with: req) { data, resp, err in
            let result: Result<[String: String], FetchError>
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if err != nil && status == 0 {
                result = .failure((err as? URLError)?.code == .userCancelledAuthentication ? .loginFailed : .unreachable)
            } else if status == 401 {
                result = .failure(.loginFailed)
            } else if status == 500 && ep.path == Self.igd.path {
                result = .failure(.upnpDisabled)
            } else if status == 200, let data, let xml = String(data: data, encoding: .utf8) {
                result = .success(Self.parse(xml))
            } else {
                result = .failure(.badResponse)
            }
            DispatchQueue.main.async { done(result) }
        }.resume()
    }

    private var lastCounters: (rx: Double, tx: Double, at: Date)?

    /// Live rates. Prefers the UPnP IGD rates; falls back to TR-064 counters when a login is set.
    func rates(_ done: @escaping (Result<Rates, FetchError>) -> Void) {
        call(Self.igd, "GetAddonInfos") { r in
            if case .success(let v) = r, let down = v["NewByteReceiveRate"].flatMap(Double.init),
               let up = v["NewByteSendRate"].flatMap(Double.init) {
                return done(.success(Rates(down: down, up: up)))
            }
            guard self.useAuth else {
                if case .failure(let e) = r { return done(.failure(e)) }
                return done(.failure(.badResponse))
            }
            self.counterRates(done)
        }
    }

    private func counterRates(_ done: @escaping (Result<Rates, FetchError>) -> Void) {
        call(Self.tr064, "GetTotalBytesReceived") { r1 in
            guard case .success(let a) = r1, let rx = a["NewTotalBytesReceived"].flatMap(Double.init) else {
                if case .failure(let e) = r1 { return done(.failure(e)) }
                return done(.failure(.badResponse))
            }
            self.call(Self.tr064, "GetTotalBytesSent") { r2 in
                guard case .success(let b) = r2, let tx = b["NewTotalBytesSent"].flatMap(Double.init) else {
                    if case .failure(let e) = r2 { return done(.failure(e)) }
                    return done(.failure(.badResponse))
                }
                let now = Date()
                defer { self.lastCounters = (rx, tx, now) }
                guard let last = self.lastCounters else { return done(.failure(.warmingUp)) }
                let dt = now.timeIntervalSince(last.at)
                guard dt > 0.2 else { return done(.failure(.warmingUp)) }
                // The counters are 32-bit and wrap at 4 GiB.
                func delta(_ new: Double, _ old: Double) -> Double { new >= old ? new - old : new + 4_294_967_296 - old }
                done(.success(Rates(down: delta(rx, last.rx) / dt, up: delta(tx, last.tx) / dt)))
            }
        }
    }

    func lineRates(_ done: @escaping (Rates?) -> Void) {
        call(Self.igd, "GetCommonLinkProperties") { r in
            func extract(_ r: Result<[String: String], FetchError>) -> Rates? {
                guard case .success(let v) = r,
                      let down = v["NewLayer1DownstreamMaxBitRate"].flatMap(Double.init),
                      let up = v["NewLayer1UpstreamMaxBitRate"].flatMap(Double.init) else { return nil }
                return Rates(down: down / 8, up: up / 8)
            }
            if let l = extract(r) { return done(l) }
            guard self.useAuth else { return done(nil) }
            self.call(Self.tr064, "GetCommonLinkProperties") { done(extract($0)) }
        }
    }

    static func parse(_ xml: String) -> [String: String] {
        let re = try! NSRegularExpression(pattern: "<(New[A-Za-z0-9_-]+)>([^<]*)</")
        var out: [String: String] = [:]
        for m in re.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) {
            if let k = Range(m.range(at: 1), in: xml), let v = Range(m.range(at: 2), in: xml) {
                out[String(xml[k])] = String(xml[v])
            }
        }
        return out
    }

    // HTTP digest auth for TR-064.
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let m = challenge.protectionSpace.authenticationMethod
        guard m == NSURLAuthenticationMethodHTTPDigest || m == NSURLAuthenticationMethodHTTPBasic else {
            return completionHandler(.performDefaultHandling, nil)
        }
        if challenge.previousFailureCount > 0 || !useAuth { return completionHandler(.cancelAuthenticationChallenge, nil) }
        completionHandler(.useCredential, URLCredential(user: username, password: password, persistence: .forSession))
    }
}

extension FetchError {
    var message: String {
        switch self {
        case .unreachable: return "FRITZ!Box not reachable"
        case .loginFailed: return "Login failed – check username/password"
        case .upnpDisabled: return "No access – enter username/password, or enable “Transmit status information over UPnP” on the box"
        case .badResponse: return "Unexpected answer from the box"
        case .warmingUp: return "Measuring…"
        }
    }
}

/// Number only, in the configured unit.
func fmt(_ bytesPerSec: Double, unit: String = Settings.unit) -> String {
    let m = unit == "mbyte" ? bytesPerSec / 1_000_000 : bytesPerSec * 8 / 1_000_000
    return m >= 100 ? String(format: "%.0f", m) : m >= 10 ? String(format: "%.1f", m) : String(format: "%.2f", m)
}
func unitLabel(_ unit: String = Settings.unit) -> String { unit == "mbyte" ? "MB/s" : "Mbit/s" }
func toUnit(_ bytesPerSec: Double, _ unit: String) -> Double { unit == "mbyte" ? bytesPerSec / 1_000_000 : bytesPerSec * 8 / 1_000_000 }
func fromUnit(_ value: Double, _ unit: String) -> Double { unit == "mbyte" ? value * 1_000_000 : value * 1_000_000 / 8 }

// MARK: - Alerts

/// Fires once when a rate stays above its threshold for `Settings.alertAfter` seconds,
/// and re-arms after the rate has dropped below 90 % of the threshold.
final class AlertTracker {
    let name: String
    private var aboveSince: Date?
    private var fired = false
    init(name: String) { self.name = name }

    func reset() { aboveSince = nil; fired = false }

    func update(_ value: Double?, threshold: Double, enabled: Bool) {
        guard enabled, let value else { aboveSince = nil; return }
        if value >= threshold {
            let since = aboveSince ?? Date()
            aboveSince = since
            if !fired && Date().timeIntervalSince(since) >= Settings.alertAfter {
                fired = true
                notify(value: value, threshold: threshold)
            }
        } else if value < threshold * 0.9 {
            aboveSince = nil
            fired = false
        }
    }

    private func notify(value: Double, threshold: Double) {
        let c = UNMutableNotificationContent()
        c.title = "\(name) above \(fmt(threshold)) \(unitLabel())"
        c.body = "Currently \(fmt(value)) \(unitLabel()) on your FRITZ!Box."
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "fritzmeter-\(name)", content: c, trigger: nil))
    }
}

func requestNotificationPermission() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
}

// MARK: - Settings window

final class SettingsWindow: NSWindowController, NSWindowDelegate {
    let hostField = NSTextField(), userField = NSTextField(), passField = NSSecureTextField()
    let intervalPopup = NSPopUpButton()
    let unitPopup = NSPopUpButton()
    let downWell = NSColorWell(), upWell = NSColorWell(), alertWell = NSColorWell()
    let downAlertCheck = NSButton(checkboxWithTitle: "above", target: nil, action: nil)
    let upAlertCheck = NSButton(checkboxWithTitle: "above", target: nil, action: nil)
    let downAlertField = NSTextField(), upAlertField = NSTextField()
    let downAlertUnit = NSTextField(labelWithString: ""), upAlertUnit = NSTextField(labelWithString: "")
    let alertAfterPopup = NSPopUpButton()
    static let alertDelays: [Double] = [0, 5, 10, 30, 60, 300]
    private var shownUnit = "mbit"
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    var onSave: (() -> Void)?
    static let intervals: [Double] = [1, 2, 3, 5, 10, 30]

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 400),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "FritzMeter Settings"
        super.init(window: w)
        w.delegate = self

        hostField.placeholderString = "fritz.box or 192.168.178.1"
        userField.placeholderString = "optional"
        passField.placeholderString = "optional"
        for i in Self.intervals { intervalPopup.addItem(withTitle: i == 1 ? "1 second" : "\(Int(i)) seconds") }
        unitPopup.addItems(withTitles: ["Mbit/s (megabits)", "MB/s (megabytes)"])
        for well in [downWell, upWell, alertWell] {
            well.translatesAutoresizingMaskIntoConstraints = false
            well.widthAnchor.constraint(equalToConstant: 44).isActive = true
            well.heightAnchor.constraint(equalToConstant: 22).isActive = true
        }
        let resetColors = NSButton(title: "Reset colors", target: self, action: #selector(resetColors))
        resetColors.controlSize = .small
        let numberFormatter = NumberFormatter()
        numberFormatter.numberStyle = .decimal
        numberFormatter.minimum = 0.01
        numberFormatter.maximumFractionDigits = 2
        for f in [downAlertField, upAlertField] {
            f.formatter = numberFormatter
            f.alignment = .right
            f.translatesAutoresizingMaskIntoConstraints = false
            f.widthAnchor.constraint(equalToConstant: 70).isActive = true
        }
        unitPopup.target = self
        unitPopup.action = #selector(unitChanged)
        for d in Self.alertDelays {
            alertAfterPopup.addItem(withTitle: d == 0 ? "immediately" : d < 60 ? "\(Int(d)) seconds" : "\(Int(d / 60)) minute\(d == 60 ? "" : "s")")
        }
        func alertRow(_ check: NSButton, _ field: NSTextField, _ unit: NSTextField) -> NSStackView {
            let row = NSStackView(views: [check, field, unit]); row.spacing = 6
            return row
        }
        func wellRow(_ well: NSColorWell, _ note: String) -> NSStackView {
            let l = NSTextField(labelWithString: note)
            l.textColor = .secondaryLabelColor; l.font = .systemFont(ofSize: 11)
            let row = NSStackView(views: [well, l]); row.spacing = 8
            return row
        }
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: 11)

        let hint = NSTextField(wrappingLabelWithString:
            "Username and password are only needed if “Transmit status information over UPnP” is disabled on the box. The password is stored in the macOS keychain.")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "FRITZ!Box:"), hostField],
            [NSTextField(labelWithString: "Username:"), userField],
            [NSTextField(labelWithString: "Password:"), passField],
            [NSTextField(labelWithString: "Refresh every:"), intervalPopup],
            [NSTextField(labelWithString: "Unit:"), unitPopup],
            [NSTextField(labelWithString: "Download color:"), wellRow(downWell, "above 1 Mbit/s")],
            [NSTextField(labelWithString: "Upload color:"), wellRow(upWell, "above 1 Mbit/s")],
            [NSTextField(labelWithString: "Line full color:"), wellRow(alertWell, "above 80 % of the line rate")],
            [NSGridCell.emptyContentView, resetColors],
            [NSTextField(labelWithString: "Download alert:"), alertRow(downAlertCheck, downAlertField, downAlertUnit)],
            [NSTextField(labelWithString: "Upload alert:"), alertRow(upAlertCheck, upAlertField, upAlertUnit)],
            [NSTextField(labelWithString: "Notify after:"), alertAfterPopup],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.column(at: 1).width = 300
        for i in [5, 6, 7, 9, 10] { grid.row(at: i).yPlacement = .center }

        let test = NSButton(title: "Test", target: self, action: #selector(testConnection))
        let save = NSButton(title: "Save", target: self, action: #selector(save))
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [statusLabel, test, save])
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [grid, hint, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        w.contentView = stack
        NSLayoutConstraint.activate([
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            stack.widthAnchor.constraint(equalToConstant: 460),
        ])
        w.setContentSize(stack.fittingSize)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        hostField.stringValue = Settings.host
        userField.stringValue = Settings.username
        passField.stringValue = Settings.password
        let idx = Self.intervals.firstIndex(of: Settings.interval) ?? 1
        intervalPopup.selectItem(at: idx)
        unitPopup.selectItem(at: Settings.unit == "mbyte" ? 1 : 0)
        shownUnit = Settings.unit
        downAlertCheck.state = Settings.downAlertOn ? .on : .off
        upAlertCheck.state = Settings.upAlertOn ? .on : .off
        downAlertField.doubleValue = (toUnit(Settings.downAlertBytes, shownUnit) * 100).rounded() / 100
        upAlertField.doubleValue = (toUnit(Settings.upAlertBytes, shownUnit) * 100).rounded() / 100
        downAlertUnit.stringValue = unitLabel(shownUnit); upAlertUnit.stringValue = unitLabel(shownUnit)
        alertAfterPopup.selectItem(at: Self.alertDelays.firstIndex(of: Settings.alertAfter) ?? 2)
        loadColors()
        statusLabel.stringValue = ""
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private var draftClient: FritzClient {
        FritzClient(host: hostField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? "fritz.box"
                        : hostField.stringValue.trimmingCharacters(in: .whitespaces),
                    username: userField.stringValue, password: passField.stringValue)
    }

    @objc func testConnection() {
        statusLabel.stringValue = "Testing…"
        statusLabel.textColor = .secondaryLabelColor
        let client = draftClient
        client.rates { [weak self] r in
            client.invalidate()
            switch r {
            case .success(let v):
                let u = self?.unitPopup.indexOfSelectedItem == 1 ? "mbyte" : "mbit"
                self?.statusLabel.stringValue = "OK – ↓ \(fmt(v.down, unit: u))  ↑ \(fmt(v.up, unit: u)) \(unitLabel(u))"
                self?.statusLabel.textColor = .systemGreen
            case .failure(let e):
                self?.statusLabel.stringValue = e.message
                self?.statusLabel.textColor = .systemRed
            }
        }
    }

    @objc func save() {
        Settings.host = hostField.stringValue.trimmingCharacters(in: .whitespaces)
        Settings.username = userField.stringValue
        Settings.password = passField.stringValue
        Settings.interval = Self.intervals[max(0, intervalPopup.indexOfSelectedItem)]
        Settings.unit = unitPopup.indexOfSelectedItem == 1 ? "mbyte" : "mbit"
        Settings.downAlertOn = downAlertCheck.state == .on
        Settings.upAlertOn = upAlertCheck.state == .on
        if downAlertField.doubleValue > 0 { Settings.downAlertBytes = fromUnit(downAlertField.doubleValue, shownUnit) }
        if upAlertField.doubleValue > 0 { Settings.upAlertBytes = fromUnit(upAlertField.doubleValue, shownUnit) }
        Settings.alertAfter = Self.alertDelays[max(0, alertAfterPopup.indexOfSelectedItem)]
        if Settings.downAlertOn || Settings.upAlertOn { requestNotificationPermission() }
        Settings.setColor(downWell.color, "downColor")
        Settings.setColor(upWell.color, "upColor")
        Settings.setColor(alertWell.color, "alertColor")
        NSColorPanel.shared.close()
        onSave?()
        close()
    }

    /// Keeps the alert thresholds equal in bandwidth when switching between Mbit/s and MB/s.
    @objc func unitChanged() {
        let newUnit = unitPopup.indexOfSelectedItem == 1 ? "mbyte" : "mbit"
        guard newUnit != shownUnit else { return }
        for f in [downAlertField, upAlertField] where f.doubleValue > 0 {
            f.doubleValue = (toUnit(fromUnit(f.doubleValue, shownUnit), newUnit) * 100).rounded() / 100
        }
        shownUnit = newUnit
        downAlertUnit.stringValue = unitLabel(newUnit); upAlertUnit.stringValue = unitLabel(newUnit)
    }

    func loadColors() {
        downWell.color = Settings.color("downColor")
        upWell.color = Settings.color("upColor")
        alertWell.color = Settings.color("alertColor")
    }

    @objc func resetColors() {
        downWell.color = Settings.defaultColors["downColor"]!
        upWell.color = Settings.defaultColors["upColor"]!
        alertWell.color = Settings.defaultColors["alertColor"]!
    }

    func windowWillClose(_ n: Notification) { NSColorPanel.shared.close() }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let infoDown = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let infoUp = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let infoLine = NSMenuItem(title: "Line: –", action: nil, keyEquivalent: "")
    let infoError = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    lazy var settingsWindow: SettingsWindow = {
        let w = SettingsWindow()
        w.onSave = { [weak self] in self?.restart() }
        return w
    }()

    var client = FritzClient(host: Settings.host, username: Settings.username, password: Settings.password)
    var line: Rates?
    var last: Rates?
    var timer: Timer?, lineTimer: Timer?
    let downAlert = AlertTracker(name: "Download"), upAlert = AlertTracker(name: "Upload")

    func applicationDidFinishLaunching(_ n: Notification) {
        UNUserNotificationCenter.current().delegate = self
        if Settings.downAlertOn || Settings.upAlertOn { requestNotificationPermission() }
        installEditMenu()
        for i in [infoDown, infoUp, infoLine, infoError] { menu.addItem(i) }
        infoError.isHidden = true
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open FRITZ!Box", action: #selector(openBox), keyEquivalent: "o").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit FritzMeter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        updateLoginState()
        restart()
        if Settings.d.object(forKey: "host") == nil { openSettings() }   // first launch
    }

    func restart() {
        client.invalidate()
        client = FritzClient(host: Settings.host, username: Settings.username, password: Settings.password)
        line = nil; last = nil
        downAlert.reset(); upAlert.reset()
        render(nil)
        timer?.invalidate(); lineTimer?.invalidate()
        poll(); pollLine()
        timer = Timer.scheduledTimer(withTimeInterval: Settings.interval, repeats: true) { [weak self] _ in self?.poll() }
        lineTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.pollLine() }
    }

    func poll() {
        client.rates { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let v): self.last = v; self.render(v)
            case .failure(let e): self.last = nil; self.render(nil, error: e)
            }
            switch r {
            case .success(let v):
                self.downAlert.update(v.down, threshold: Settings.downAlertBytes, enabled: Settings.downAlertOn)
                self.upAlert.update(v.up, threshold: Settings.upAlertBytes, enabled: Settings.upAlertOn)
            case .failure(.warmingUp): break
            case .failure:
                self.downAlert.update(nil, threshold: 0, enabled: false)
                self.upAlert.update(nil, threshold: 0, enabled: false)
            }
        }
    }

    func pollLine() {
        client.lineRates { [weak self] l in
            guard let self, let l else { return }
            self.line = l
            self.render(self.last)
        }
    }

    // Draws the two-line readout into a non-template image so colors survive the menu bar.
    func render(_ r: Rates?, error: FetchError? = nil) {
        let appearance = item.button?.effectiveAppearance ?? NSApp.effectiveAppearance
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let neutral: NSColor = dark ? .white : .black
        // Below 1 Mbit/s the value stays neutral; above it uses the direction color,
        // above 80 % of the line rate the alert color.
        func color(_ v: Double?, _ max: Double?, _ key: String) -> NSColor {
            guard let v else { return neutral.withAlphaComponent(0.5) }
            if let max, max > 0, v / max > 0.8 { return Settings.color("alertColor") }
            return v * 8 >= 1_000_000 ? Settings.color(key) : neutral
        }
        var upC = NSColor.clear, downC = NSColor.clear
        appearance.performAsCurrentDrawingAppearance {   // resolve dynamic system colors for the menu bar
            upC = color(r?.up, line?.up, "upColor").usingColorSpace(.sRGB) ?? neutral
            downC = color(r?.down, line?.down, "downColor").usingColorSpace(.sRGB) ?? neutral
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let upS = (r.map { fmt($0.up) } ?? "–") + " ↑"
        let downS = (r.map { fmt($0.down) } ?? "–") + " ↓"
        let upA: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: upC]
        let downA: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: downC]
        let width = ceil(max(("888.88 ↑" as NSString).size(withAttributes: upA).width,
                             (upS as NSString).size(withAttributes: upA).width,
                             (downS as NSString).size(withAttributes: downA).width)) + 2
        let height: CGFloat = 22
        let img = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let u = (upS as NSString).size(withAttributes: upA), d = (downS as NSString).size(withAttributes: downA)
            (upS as NSString).draw(at: NSPoint(x: width - u.width, y: height / 2 - 0.5), withAttributes: upA)
            (downS as NSString).draw(at: NSPoint(x: width - d.width, y: height / 2 - d.height + 0.5), withAttributes: downA)
            return true
        }
        img.isTemplate = false
        item.button?.image = img
        item.button?.toolTip = "FRITZ!Box \(Settings.host) – \(unitLabel())"

        infoDown.title = "Download: " + (r.map { "\(fmt($0.down)) \(unitLabel())" } ?? "–")
        infoUp.title = "Upload: " + (r.map { "\(fmt($0.up)) \(unitLabel())" } ?? "–")
        if let l = line { infoLine.title = "Line: ↓ \(fmt(l.down))  ↑ \(fmt(l.up)) \(unitLabel())" }
        infoError.isHidden = error == nil
        infoError.title = error?.message ?? ""
    }

    func installEditMenu() {
        // Accessory apps have no visible menu; this keeps ⌘X/⌘C/⌘V/⌘A working in text fields.
        let main = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem()
        main.addItem(appItem); main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appItem.submenu = appMenu
        NSApp.mainMenu = main
    }

    // Show alerts as banners even while the settings window is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    @objc func openSettings() { settingsWindow.show() }
    @objc func openBox() { if let u = URL(string: "http://\(Settings.host)") { NSWorkspace.shared.open(u) } }

    @objc func toggleLogin() {
        let s = SMAppService.mainApp
        do { if s.status == .enabled { try s.unregister() } else { try s.register() } } catch { NSSound.beep() }
        updateLoginState()
    }
    func updateLoginState() { loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
