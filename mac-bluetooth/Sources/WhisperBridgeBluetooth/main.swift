import AppKit
import BridgeBLECore
import CoreBluetooth
import CoreImage
import ServiceManagement

/// One menu for the receiver, network pairing and optional Bluetooth.
final class BridgeApp: NSObject, NSApplicationDelegate, NSMenuDelegate, CBCentralManagerDelegate, CBPeripheralDelegate {
    private enum RadioState: Equatable {
        case disabled, starting, unauthorized, poweredOff, unsupported, scanning, failed(String)
    }

    private var statusItem: NSStatusItem!
    private let stateLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private let phoneLine = NSMenuItem(title: "phone: not connected", action: nil, keyEquivalent: "")
    private let receiverLine = NSMenuItem(title: "Receiver: checking…", action: nil, keyEquivalent: "")
    private let lastLine = NSMenuItem(title: "Last message: none yet", action: nil, keyEquivalent: "")
    private let privacyItem = NSMenuItem(title: "Open Bluetooth Privacy Settings…",
                                         action: #selector(openPrivacy), keyEquivalent: "")
    private var pairWindow: NSWindow?

    /// The Mac is the Bluetooth central: it scans for phones advertising the
    /// WhisperBridge service (app open on a Bluetooth profile) and connects to each.
    private var central: CBCentralManager!
    private lazy var receiver = newReceiver()
    private func newReceiver() -> LocalReceiver {
        LocalReceiver(port: port, script: Bundle.main.resourceURL?.appendingPathComponent("mac-server/server.py"))
    }
    private var paused = false
    private let power = NSMenuItem(title: "Stop receiver", action: #selector(toggleReceiver), keyEquivalent: "")
    private let login = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
    private var routes: ReceiverStatus?
    private var receiverDetail = "Checking receiver…"
    private let wifi = NSMenuItem(title: "Pair over Wi-Fi…", action: #selector(pairWiFi), keyEquivalent: "p")
    private let tail = NSMenuItem(title: "Pair over Tailscale…", action: #selector(pairTail), keyEquivalent: "")
    private let ble = NSMenuItem(title: "Pair over Bluetooth…", action: #selector(pairBLE), keyEquivalent: "")
    private let toggle = NSMenuItem(title: "Enable Bluetooth", action: #selector(toggleBLE), keyEquivalent: "")
    private var enabled: Bool { !UserDefaults.standard.bool(forKey: "disableBluetooth") }
    private final class Link {
        let peripheral: CBPeripheral
        var messageChar: CBCharacteristic?
        var ackChar: CBCharacteristic?
        var subscribed = false
        var reassembler = BLEReassembler()
        init(_ p: CBPeripheral) { peripheral = p }
    }
    private var links: [UUID: Link] = [:]
    private var replay = BLEReplayGuard()
    private var subscribedCount: Int { links.values.filter(\.subscribed).count }
    private var radio: RadioState = .starting { didSet { refresh() } }
    private var receiverUp: Bool? { didSet { refresh() } }
    private var lastMessage: (Date, String)? { didSet { refresh() } }
    private var receiverTimer: Timer?

    private let port = UserDefaults.standard.integer(forKey: "receiverPort").nonZero ?? 9877
    private lazy var forwarder = ReceiverForwarder(port: port)
    private var macName: String { Host.current().localizedName ?? "Mac" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        let title = NSMenuItem(title: "Whisper Bridge", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        for item in [stateLine, phoneLine, receiverLine, lastLine] {
            item.isEnabled = false
            menu.addItem(item)
        }
        privacyItem.target = self
        menu.addItem(privacyItem)
        menu.addItem(.separator())
        for item in [wifi, tail, ble, toggle] {
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(.separator())
        for item in [power, login] {
            item.target = self
            menu.addItem(item)
        }
        let logItem = NSMenuItem(title: "Show Log", action: #selector(showLog), keyEquivalent: "l")
        logItem.target = self
        menu.addItem(logItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        refresh()
        Log.write("launched v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "?") on \(macName), receiver port \(port), token file \(PairingLink.readToken().isEmpty ? "MISSING" : "present")")

        if enabled { central = CBCentralManager(delegate: self, queue: .main) }
        else { radio = .disabled }
        checkReceiver()
        receiverTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            self?.checkReceiver()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        checkReceiver()
    }

    @objc private func toggleLogin() {
        do {
            let service = SMAppService.mainApp
            if service.status == .enabled { try service.unregister() }
            else if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            else { try service.register() }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func toggleReceiver() {
        if paused {
            paused = false
            receiver = newReceiver()
            receiverDetail = "Starting receiver…"
            receiverUp = nil
            checkReceiver()
        } else if receiver.ownsReceiver {
            paused = true
            receiver.stop()
            pairWindow?.close()
            routes = nil
            receiverDetail = "Receiver stopped"
            receiverUp = false
        }
    }

    // MARK: - Status display

    private func refresh() {
        guard statusItem != nil else { return }
        let symbol: String
        power.title = paused ? "Start receiver" : "Stop receiver"
        power.isHidden = !paused && !receiver.ownsReceiver
        toggle.state = enabled ? .on : .off
        wifi.isEnabled = networkLink(routes?.lan_ip) != nil
        tail.isEnabled = networkLink(routes?.tail_ip) != nil
        ble.isEnabled = receiverUp == true && !PairingLink.readToken().isEmpty
        switch radio {
        case .disabled: stateLine.title = "Bluetooth disabled"; symbol = "keyboard"
        case .starting:     stateLine.title = "Bluetooth: starting…"; symbol = "antenna.radiowaves.left.and.right"
        case .unauthorized: stateLine.title = "Bluetooth permission needed"
                            symbol = "exclamationmark.triangle"
        case .poweredOff:   stateLine.title = "⚠️ Bluetooth is off"; symbol = "antenna.radiowaves.left.and.right.slash"
        case .unsupported:  stateLine.title = "⚠️ Bluetooth LE not available"; symbol = "antenna.radiowaves.left.and.right.slash"
        case .failed(let why): stateLine.title = "⚠️ \(why)"; symbol = "exclamationmark.triangle"
        case .scanning:
            stateLine.title = "Bluetooth listening"
            symbol = subscribedCount == 0 ? "antenna.radiowaves.left.and.right" : "iphone.radiowaves.left.and.right"
        }
        privacyItem.isHidden = radio != .unauthorized
        let connecting = links.count - subscribedCount
        phoneLine.title = subscribedCount == 0
            ? (connecting > 0 ? "Connecting to phone…" : "No Bluetooth phones connected")
            : (subscribedCount == 1 ? "One phone connected" : "phones: \(subscribedCount) connected")
        phoneLine.isHidden = radio != .scanning
        receiverLine.title = receiverDetail
        if let (date, text) = lastMessage {
            let time = DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
            lastLine.title = "Last message \(time): \(text)"
        } else {
            lastLine.title = "Last message: none yet"
        }

        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Whisper Bridge")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = receiverUp != true
        statusItem.button?.toolTip = [stateLine.title, phoneLine.title, receiverLine.title].joined(separator: "\n")
    }

    func applicationWillTerminate(_ notification: Notification) {
        receiverTimer?.invalidate()
        receiver.stop()
    }

    @objc private func toggleBLE() {
        UserDefaults.standard.set(enabled, forKey: "disableBluetooth")
        if enabled {
            central = CBCentralManager(delegate: self, queue: .main)
            radio = .starting
        } else {
            if central?.state == .poweredOn {
                central.stopScan()
                for link in links.values { central.cancelPeripheralConnection(link.peripheral) }
            }
            central?.delegate = nil
            central = nil
            links.removeAll()
            radio = .disabled
        }
    }

    private func checkReceiver() {
        guard !paused else { return }
        receiver.check { [weak self] state in
            guard let self else { return }
            self.routes = nil
            switch state {
            case .ready(let routes):
                self.routes = routes
                self.receiverDetail = "Receiver ready on port \(self.port)"
                self.receiverUp = true
            case .unavailable(let reason):
                self.receiverDetail = reason
                self.receiverUp = false
            case .starting:
                self.receiverDetail = "Starting receiver…"
                self.receiverUp = nil
            }
        }
    }

    @objc private func showLog() {
        NSWorkspace.shared.open(Log.url)
    }

    @objc private func openPrivacy() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!
        NSWorkspace.shared.open(url)
    }

    // MARK: - Pair window

    private func networkLink(_ host: String?) -> String? {
        PairingLink.network(host: host, token: PairingLink.readToken(), macName: macName, port: port)
    }

    @objc private func pairWiFi() { showPairWindow(networkLink(routes?.lan_ip), route: "Wi-Fi") }
    @objc private func pairTail() { showPairWindow(networkLink(routes?.tail_ip), route: "Tailscale") }
    @objc private func pairBLE() {
        if !enabled { toggleBLE() }
        let token = PairingLink.readToken()
        guard !token.isEmpty else { return }
        showPairWindow(PairingLink.bluetooth(token: token, macName: macName, port: port), route: "Bluetooth")
    }

    private func showPairWindow(_ link: String?, route: String) {
        guard let link, let image = Self.qrImage(link, side: 280) else { checkReceiver(); return }
        pairWindow?.close()
        let qr = NSImageView(image: image)
        qr.imageScaling = .scaleNone
        qr.wantsLayer = true
        qr.layer?.backgroundColor = NSColor.white.cgColor
        qr.widthAnchor.constraint(equalToConstant: 300).isActive = true
        qr.heightAnchor.constraint(equalToConstant: 300).isActive = true
        let heading = NSTextField(labelWithString: "Pair over \(route)")
        heading.font = .boldSystemFont(ofSize: 17)
        let detail: String
        switch route {
        case "Bluetooth": detail = "Keep the app open on your phone for text and keys. Tap Test to check the link."
        case "Tailscale": detail = "Sign in to the same Tailscale network on both devices."
        default: detail = "Connect both devices to the same local network."
        }
        let steps = NSTextField(wrappingLabelWithString:
            "In Whisper Bridge on your phone, choose Scan QR and point the camera here.\n" + detail)
        steps.preferredMaxLayoutWidth = 300
        let warning = NSTextField(wrappingLabelWithString: "This code grants access to your Mac. Keep it private.")
        warning.preferredMaxLayoutWidth = 300
        warning.textColor = .secondaryLabelColor
        warning.font = .systemFont(ofSize: 11)
        let copy = NSButton(title: "Copy link", target: nil, action: nil)
        let copied = NSTextField(labelWithString: "")
        copied.textColor = .secondaryLabelColor
        copy.target = PairCopyTarget.shared
        copy.action = #selector(PairCopyTarget.copy(_:))
        PairCopyTarget.shared.link = link
        PairCopyTarget.shared.feedback = copied

        let buttons = NSStackView(views: [copy, copied])
        let stack = NSStackView(views: [heading, qr, steps, warning, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 520),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Whisper Bridge"
        window.contentView = stack
        window.isReleasedWhenClosed = false
        window.delegate = PairCopyTarget.shared   // forget the link when closed
        window.center()
        pairWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private static func qrImage(_ text: String, side: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = floor(side / output.extent.width)
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    // MARK: - Central

    private static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let names: [CBManagerState: String] = [.unknown: "unknown", .resetting: "resetting", .unsupported: "unsupported",
                                               .unauthorized: "UNAUTHORIZED", .poweredOff: "poweredOff", .poweredOn: "poweredOn"]
        Log.write("bluetooth state: \(names[central.state] ?? "\(central.state.rawValue)") (authorization \(CBManager.authorization.rawValue))")
        switch central.state {
        case .poweredOn:
            radio = .scanning
            startScanning()
        case .unauthorized:
            radio = .unauthorized
        case .poweredOff:
            radio = .poweredOff
        case .unsupported:
            radio = .unsupported
        default:
            radio = .starting
        }
        if central.state != .poweredOn { links.removeAll(); refresh() }
    }

    private func startScanning() {
        guard central?.state == .poweredOn else { return }
        // phones already linked to this Mac at the system level don't show up in scans.
        for p in central.retrieveConnectedPeripherals(withServices: [CBUUID(string: BLEProtocol.serviceUUID)])
        where links[p.identifier] == nil {
            Log.write("system-connected phone \(Self.short(p.identifier)) · connecting")
            connect(p)
        }
        if !central.isScanning {
            Log.write("scanning for phones")
            central.scanForPeripherals(withServices: [CBUUID(string: BLEProtocol.serviceUUID)],
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    private func connect(_ p: CBPeripheral) {
        let link = Link(p)
        links[p.identifier] = link
        p.delegate = self
        central.connect(p)
        refresh()
        // A connect that never completes is cancelled so the next advertisement retries.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, let current = self.links[p.identifier], current === link, !link.subscribed else { return }
            Log.write("connect/setup to \(Self.short(p.identifier)) timed out at state \(p.state.rawValue) · cancelling")
            self.central.cancelPeripheralConnection(p)
            self.links[p.identifier] = nil
            self.refresh()
            self.restartScan()
        }
    }

    /// Scanning without duplicates reports each phone once; restart to see it again.
    private func restartScan() {
        guard central?.state == .poweredOn else { return }
        central.stopScan()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.startScanning() }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard links[peripheral.identifier] == nil else { return }
        Log.write("didDiscover \(Self.short(peripheral.identifier)) RSSI \(RSSI) · connecting")
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Log.write("didConnect \(Self.short(peripheral.identifier)); max write \(peripheral.maximumWriteValueLength(for: .withResponse))")
        peripheral.discoverServices([CBUUID(string: BLEProtocol.serviceUUID)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Log.write("didFailToConnect \(Self.short(peripheral.identifier)): \(error.map(Log.describe) ?? "no error")")
        links[peripheral.identifier] = nil
        refresh()
        restartScan()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Log.write("didDisconnect \(Self.short(peripheral.identifier)): \(error.map(Log.describe) ?? "clean")")
        links[peripheral.identifier] = nil
        refresh()
        restartScan()   // auto-reconnect when the phone advertises again
    }

    // The OS can keep the physical link alive when the phone app exits or
    // switches profiles. A new service needs new characteristics and a hello.
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard invalidatedServices.contains(where: { $0.uuid == CBUUID(string: BLEProtocol.serviceUUID) }),
              let link = links[peripheral.identifier], link.peripheral === peripheral else { return }
        Log.write("bridge service invalidated on \(Self.short(peripheral.identifier))")
        endSubscription(link)
    }

    private func endSubscription(_ link: Link) {
        link.subscribed = false
        link.messageChar = nil
        link.ackChar = nil
        link.reassembler = BLEReassembler()
        link.peripheral.delegate = nil
        refresh()
        // Keep this entry until didDisconnect so another scan cannot race
        // the cancellation. Only this phone is affected.
        central.cancelPeripheralConnection(link.peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: BLEProtocol.serviceUUID) }) else {
            Log.write("service missing on \(Self.short(peripheral.identifier)): \(error.map(Log.describe) ?? "not found")")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics([CBUUID(string: BLEProtocol.messageCharacteristicUUID),
                                            CBUUID(string: BLEProtocol.ackCharacteristicUUID)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let link = links[peripheral.identifier] else { return }
        link.messageChar = service.characteristics?.first { $0.uuid == CBUUID(string: BLEProtocol.messageCharacteristicUUID) }
        link.ackChar = service.characteristics?.first { $0.uuid == CBUUID(string: BLEProtocol.ackCharacteristicUUID) }
        guard let messageChar = link.messageChar, link.ackChar != nil else {
            Log.write("characteristics missing on \(Self.short(peripheral.identifier)): \(error.map(Log.describe) ?? "not found")")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.setNotifyValue(true, for: messageChar)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = links[peripheral.identifier], characteristic === link.messageChar else { return }
        guard error == nil, characteristic.isNotifying else {
            Log.write("subscription ended on \(Self.short(peripheral.identifier)): \(error.map(Log.describe) ?? "notifications off")")
            endSubscription(link)
            return
        }
        link.subscribed = true
        Log.write("subscribed to phone \(Self.short(peripheral.identifier)); \(subscribedCount) connected")
        refresh()
        // Sealed hello: tells the phone this Mac's name and lets it check the pairing.
        let token = PairingLink.readToken()
        if !token.isEmpty, let hello = ReceiverForwarder.seal(.hello(mac: macName), token: token) {
            write(hello, to: link)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = links[peripheral.identifier], characteristic === link.messageChar else { return }
        if let error {
            Log.write("notification error from \(Self.short(peripheral.identifier)): \(Log.describe(error))")
            endSubscription(link)
            return
        }
        guard let value = characteristic.value else { return }
        link.reassembler.expire(now: Date())   // drop half-sent messages older than the timeout
        Log.write("frame: \(value.count) bytes from \(Self.short(peripheral.identifier))")
        switch link.reassembler.add(value) {
        case .incomplete:
            break
        case .complete(let id, let payload):
            Log.write("message \(id) complete: \(payload.count) bytes sealed")
            handle(id: id, payload: payload, link: link)
        case .rejected(let id, let reason):
            Log.write("message \(id.map(String.init) ?? "?") rejected by framing: \(reason)")
            if let id { sendAck(BLEAck(id: id, ok: false, message: reason), to: link, sealed: false) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error, let link = links[peripheral.identifier], characteristic === link.ackChar {
            Log.write("ack write FAILED to \(Self.short(peripheral.identifier)): \(Log.describe(error))")
            endSubscription(link)
        }
    }

    private func handle(id: UInt16, payload: Data, link: Link) {
        guard receiverUp == true else {
            sendAck(BLEAck(id: id, ok: false, message: "Check the Mac receiver"), to: link,
                    sealed: true, token: PairingLink.readToken())
            return
        }
        // Read per message so a re-paired or rotated receiver token applies at once.
        let token = PairingLink.readToken()
        switch forwarder.decide(sealed: payload, token: token, replay: &replay) {
        case .refuse(let reason):
            Log.write("message \(id) refused: \(reason)")
            lastMessage = (Date(), "refused · \(reason)")
            // Plain (unsealed) error ack: the phone may hold the wrong key. It only
            // accepts unsealed acks that report failure, so this can't fake "Sent".
            sendAck(BLEAck(id: id, ok: false, message: reason), to: link, sealed: false)
        case .forward(let request, let isProbe):
            LocalReceiver.session.dataTask(with: request) { [weak self] data, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode
                let ack = ReceiverForwarder.ack(id: id, isProbe: isProbe, status: status, body: data,
                                                error: error?.localizedDescription)
                DispatchQueue.main.async {
                    guard let self else { return }
                    Log.write("message \(id) \(isProbe ? "probe" : "send") → receiver HTTP \(status.map(String.init) ?? "no answer (\(error?.localizedDescription ?? "?"))") → ack ok=\(ack.ok)")
                    if status == nil || status == 401 { self.checkReceiver() }
                    self.lastMessage = (Date(), isProbe ? "Test from phone · \(ack.message)" : ack.message)
                    self.sendAck(ack, to: link, sealed: true, token: token)
                }
            }.resume()
        }
    }

    private func sendAck(_ ack: BLEAck, to link: Link, sealed: Bool, token: String = "") {
        let data = sealed ? ReceiverForwarder.seal(ack, token: token) : try? JSONEncoder().encode(ack)
        guard let data else { return }
        write(data, to: link)
    }

    private func write(_ data: Data, to link: Link) {
        guard links[link.peripheral.identifier] === link, link.subscribed,
              let ackChar = link.ackChar, link.peripheral.state == .connected else {
            Log.write("ack dropped: phone \(Self.short(link.peripheral.identifier)) not connected")
            return
        }
        link.peripheral.writeValue(data, for: ackChar, type: .withResponse)
    }
}

/// Append-only diagnostics log at ~/Library/Logs/WhisperBridgeBluetooth.log.
/// State transitions, connections, sizes and HTTP statuses only: never the
/// token or message text. Rotates at 1 MB (one previous file kept).
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/WhisperBridgeBluetooth.log")
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static var verboseEnabled = UserDefaults.standard.bool(forKey: "verboseLog")

    static func write(_ line: String, verbose: Bool = false) {
        if verbose && !verboseEnabled { return }
        let entry = "\(formatter.string(from: Date())) \(line)\n"
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
            let old = url.appendingPathExtension("1")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(entry.utf8))
    }

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
    }
}

/// Copy button target; also drops the link (and token) when the window closes.
final class PairCopyTarget: NSObject, NSWindowDelegate {
    static let shared = PairCopyTarget()
    var link = ""
    weak var feedback: NSTextField?

    @objc func copy(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        feedback?.stringValue = "Copied"
    }

    func windowWillClose(_ notification: Notification) {
        link = ""
        (notification.object as? NSWindow)?.contentView = nil
    }
}

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}

let app = NSApplication.shared
let helper = BridgeApp()
app.delegate = helper
app.setActivationPolicy(.accessory)
app.run()
