// SPDX-License-Identifier: AGPL-3.0-or-later
//
// EasyConn / Carbit PXC client for CFMOTO displays, written for iOS from the
// documentation and behaviour of OpenCfMoto (https://github.com/zanderp/open-cfmoto,
// AGPL-3.0-or-later, © Alexandru and OpenCfMoto contributors).
//
// Topology: THE PHONE IS THE SERVER.
//  1. Open TCP servers on 10920, 10921 and 10922.
//  2. Send a probe (cmd 0x70000010, JSON) to bike:10930; the bike answers {"status":true}.
//  3. The bike connects BACK to our ports and drives the handshake.
//  4. Over 10921/10920 it negotiates video and requests H.264 frames one by one.
import Foundation
import UIKit

// Changed for CFDash (2026-12-26 to 2026-12-28): own frame source, lock screen statistics,
// 10 frames/s, loopback for the simulated display, faster reconnect after switching on, English messages,
// continuous probing until connected, no drawing without a display.

final class BikeLink {
    static let portMediaData: UInt16 = 10920
    static let portMediaCtrl: UInt16 = 10921
    static let portPxcCtrl: UInt16 = 10922
    static let probePort: UInt16 = 10930
    /// The bike only knows the official Android app, so we introduce ourselves as that app.
    static let spoofedPackage = "com.cfmoto.cfmotointernational"

    var onStatus: ((String) -> Void)?
    /// Reports whether the display is currently connected.
    var onLink: ((Bool) -> Void)?
    var targetFps = 15
    var bitrate = 2_500_000
    private let sourceFactory: FrameSourceFactory
    /// For the log: "app" or "broadcast".
    private let role: String

    init(role: String, source: @escaping FrameSourceFactory) {
        self.role = role
        sourceFactory = source
    }

    /// Called after every frame sent (for the lock screen test).
    var onFrameSent: ((_ repeated: Bool) -> Void)?
    /// App state ("active", "background"…) for the periodic log line.
    var stateProvider: (() -> String)?

    private let lock = NSLock()
    private var running = false
    private var generation = 0
    private var listeners: [TcpListener] = []
    private var clients: [TcpSocket] = []
    private var probed = false
    private var everConnected = false
    private var reprobing = false
    private var myIp = ""
    private var bikeIp = ""
    /// The bike's IP was entered by hand (it is not changed on reconnect).
    private var manualBike = false
    /// Time of the last frame sent (seconds since the reference date).
    private var lastFrameTime: TimeInterval = 0
    private var reconnectAttempts = 0
    private var negW = 800
    private var negH = 384
    private var encoder: H264Encoder?
    private var pattern: FrameSource?
    private var framesSent = 0
    private var framesRepeated = 0
    private var heartbeatsSeen = 0
    private var timeSyncSeen = 0
    private var touchSeen = 0
    private let phoneUuid = UUID().uuidString.lowercased()

    // MARK: - Life cycle

    private func alive(_ gen: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && generation == gen
    }

    private func status(_ s: String) {
        onStatus?(s)
    }

    @discardableResult
    func start(manualBikeIp: String) -> Bool {
        stop()

        logLine("---- CFDash \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(role)) ----")
        logLine("Device: \(UIDevice.current.model) iOS \(UIDevice.current.systemVersion)")

        let interfaces = wifiInterfaces()
        if interfaces.isEmpty { logLine("no Wi-Fi, waiting for the bike") }
        for i in interfaces {
            logLine("interface \(i.iface): ip=\(i.ip) bike (assumed)=\(i.gateway)")
        }
        let wifi = interfaces.first(where: { $0.iface == "en0" }) ?? interfaces.first
        let manual = manualBikeIp.trimmingCharacters(in: .whitespaces)

        lock.lock()
        generation += 1
        let gen = generation
        running = true
        probed = false
        everConnected = false
        reprobing = false
        framesSent = 0
        framesRepeated = 0
        heartbeatsSeen = 0
        timeSyncSeen = 0
        touchSeen = 0
        myIp = wifi?.ip ?? ""
        bikeIp = manual.isEmpty ? wifi?.gateway ?? "" : manual
        manualBike = !manual.isEmpty
        reconnectAttempts = 0
        lock.unlock()

        logLine("own IP=\(myIp)  bike IP=\(bikeIp)")
        logLine("RSA key: \(RsaKeys.shared.bits) bit")

        // Listen BEFORE probing, to be ready when the bike calls back.
        var opened: [TcpListener] = []
        for port in [BikeLink.portPxcCtrl, BikeLink.portMediaCtrl, BikeLink.portMediaData] {
            do {
                opened.append(try TcpListener(port: port))
            } catch {
                logLine("!! cannot open port: \(port): \(error)")
            }
        }
        if opened.count != 3 {
            for l in opened { l.close() }
            lock.lock()
            running = false
            lock.unlock()
            status(tr("Ports in use: close the CFMOTO app or MOTO-HUB completely"))
            return false
        }
        lock.lock()
        listeners = opened
        lock.unlock()
        logLine("listening on ports 10922, 10921 and 10920")
        status(wifi == nil && manual.isEmpty ? tr("Ready, waiting for the bike’s Wi-Fi") : tr("Calling the bike …"))

        for l in opened {
            Thread.detachNewThread { [weak self] in self?.acceptLoop(l, gen) }
        }
        Thread.detachNewThread { [weak self] in self?.discover(gen) }
        Thread.detachNewThread { [weak self] in self?.statusLoop(gen) }
        return true
    }

    func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        generation += 1
        let oldListeners = listeners
        let oldClients = clients
        listeners = []
        clients = []
        let oldPattern = pattern
        let oldEncoder = encoder
        pattern = nil
        encoder = nil
        lock.unlock()

        oldPattern?.stop()
        oldEncoder?.stop()
        for c in oldClients { c.close() }
        for l in oldListeners { l.close() }
        if wasRunning {
            onLink?(false)
            logLine(tr("ended"))
            status(tr("Disconnected"))
        }
    }

    // MARK: - Probe to the bike (port 10930)

    /// Calls the bike until it answers. It is enough to start the app once.
    private func discover(_ gen: Int) {
        var round = 0
        while alive(gen), !everConnected {
            lock.lock(); let known = !bikeIp.isEmpty; lock.unlock()
            if known { probe(gen, attempts: round == 0 ? 6 : 1) }
            if probed {
                // Accepted: give the display time to connect.
                Thread.sleep(forTimeInterval: 8)
                if everConnected || !alive(gen) { return }
                probed = false
            }
            if !alive(gen) { return }
            round += 1
            if round == 1 { logLine("[PROBE] no answer yet. Open the QR page on the display, check Wi-Fi and the local network permission.") }
            status(tr("Ready, waiting for the bike’s Wi-Fi"))
            if waitForBikeWifi(gen, seconds: 10) { round = 0 }
            refreshAddresses()
        }
    }

    private func probe(_ gen: Int, attempts: Int) {
        var attempt = 0
        while alive(gen) && attempt < attempts && !probed {
            attempt += 1
            logLine("[PROBE] attempt #\(attempt) -> \(bikeIp):\(BikeLink.probePort)")
            do {
                let s = try TcpSocket.connect(host: bikeIp, port: BikeLink.probePort, bindTo: bikeIp.hasPrefix("127.") ? nil : myIp, timeoutMs: 3000)
                defer { s.close() }
                s.setReadTimeout(seconds: 5)
                let json = "{\"phoneType\":\"Android\",\"packageName\":\"\(BikeLink.spoofedPackage)\"}"
                logLine("[PROBE] -> MDNS_RESPOND (0x70000010) \(json)")
                try PxcFrame(PxcFrame.mdnsRespond, text: json).write(to: s)
                if let resp = try PxcFrame.read(from: s) {
                    let body = resp.payload.asText
                    logLine("[PROBE] <- cmd=\(hex(resp.cmd)) \(body)")
                    if resp.cmd == PxcFrame.mdnsRespondAck && body.contains("true") {
                        logLine("[PROBE] *** ACCEPTED: the bike should connect now ***")
                        probed = true
                        status(tr("The bike accepted, waiting for the connection …"))
                    } else {
                        logLine("[PROBE] !! not accepted: \(body)")
                    }
                } else {
                    logLine("[PROBE] the bike closed without an answer")
                }
            } catch {
                logLine("[PROBE] failed: \(error)")
            }
            if probed { return }
            Thread.sleep(forTimeInterval: 0.75 * Double(attempt))
        }
    }

    // MARK: - Incoming connections

    private func acceptLoop(_ listener: TcpListener, _ gen: Int) {
        let port = listener.port
        while alive(gen) {
            guard let client = listener.accept() else { break }
            if !alive(gen) {
                client.close()
                break
            }
            // 0.8.0: only the bike is accepted. Another device on the same Wi-Fi (for example
            // a public one) cannot connect to see the screen. This does not change the protocol.
            let peerIp = client.peer.components(separatedBy: ":").first ?? ""
            lock.lock()
            let expected = bikeIp
            let mine = myIp
            lock.unlock()
            // On the bike's Wi-Fi Direct network (192.168.49.x) there are only the bike and the iPhone.
            let sameDirectNet = peerIp.hasPrefix("192.168.49.") && mine.hasPrefix("192.168.49.")
            if !expected.isEmpty && peerIp != expected && !sameDirectNet {
                logLine("[:\(port)] connection from \(client.peer) rejected: not the bike (\(expected))")
                client.close()
                continue
            }
            logLine("[:\(port)] <<< bike connected from \(client.peer)")
            lock.lock()
            clients.append(client)
            let first = clients.count == 1
            everConnected = true
            reconnectAttempts = 0
            lock.unlock()
            if first { onLink?(true) }
            Thread.detachNewThread { [weak self] in
                guard let self = self else { return }
                self.readLoop(port, client, gen)
                client.close()
                self.clientClosed(client, gen)
            }
        }
    }

    private func clientClosed(_ client: TcpSocket, _ gen: Int) {
        lock.lock()
        clients.removeAll { $0 === client }
        let none = clients.isEmpty
        // Draw nothing without a display, which saves battery. The encoder stays ready.
        let idle = none ? pattern : nil
        if none { pattern = nil }
        let shouldReprobe = none && running && generation == gen && everConnected && !reprobing
        if shouldReprobe { reprobing = true }
        lock.unlock()
        idle?.stop()
        if none { onLink?(false) }
        if !shouldReprobe { return }

        // The bike dropped all connections but we are still listening: probe it again.
        status(tr("Connection lost, trying again …"))
        Thread.detachNewThread { [weak self] in
            guard let self = self else { return }
            var tries = 0
            // Ten probes in a row, then one every 10 s while the link stays active
            // (it used to give up after the tenth: switching the bike off for a while meant reconnecting by hand).
            while self.alive(gen) {
                self.lock.lock()
                let connected = !self.clients.isEmpty
                self.lock.unlock()
                if connected { break }
                tries += 1
                let quick = tries <= 10
                self.lock.lock()
                self.reconnectAttempts = tries
                self.lock.unlock()
                if quick || tries % 6 == 0 {
                    logLine("[RECONNECT] connection lost, calling again (attempt \(tries)\(quick ? "/10" : ", every 10 s"))")
                }
                // CFDash: ends early once the iPhone has joined the bike's Wi-Fi.
                // Then fast attempts again: right after joining, the display is often not reachable yet.
                if self.waitForBikeWifi(gen, seconds: quick ? min(0.5 + 0.5 * Double(tries), 4.0) : 10) { tries = 0 }
                if !self.alive(gen) { break }
                self.refreshAddresses()
                self.probed = false
                self.framesSent = 0
                self.probe(gen, attempts: 2)
                Thread.sleep(forTimeInterval: 2.5)
            }
            self.lock.lock()
            self.reprobing = false
            self.lock.unlock()
        }
    }

    private func readLoop(_ port: UInt16, _ sock: TcpSocket, _ gen: Int) {
        let tag = ":\(port)"
        if port == BikeLink.portPxcCtrl {
            logLine("[\(tag)] control channel (16-byte header)")
            while alive(gen) {
                let frame: PxcFrame
                do {
                    guard let f = try PxcFrame.read(from: sock) else {
                        logLine("[\(tag)] the bike closed the connection")
                        return
                    }
                    frame = f
                } catch {
                    logLine("[\(tag)] invalid packet: \(error)")
                    return
                }
                do {
                    try handleControl(tag, frame, sock, gen)
                } catch {
                    logLine("[\(tag)] error answering \(hex(frame.cmd)): \(error)")
                    return
                }
            }
        } else {
            logLine("[\(tag)] video channel (8-byte header)")
            while alive(gen) {
                guard let h = sock.readFully(8) else {
                    logLine("[\(tag)] the bike closed the video connection")
                    return
                }
                let cmdType = Int(Int16(bitPattern: h.le16(0)))
                let len = Int(h.le16(2))
                guard let body = sock.readFully(len) else {
                    logLine("[\(tag)] incomplete packet (cmd \(cmdType), \(len) bytes)")
                    return
                }
                do {
                    try handleMedia(tag, cmdType, body, sock)
                } catch {
                    logLine("[\(tag)] error answering cmd \(cmdType): \(error)")
                    return
                }
            }
        }
    }

    // MARK: - Control plane (10922)

    private func handleControl(_ tag: String, _ frame: PxcFrame, _ sock: TcpSocket, _ gen: Int) throws {
        switch frame.cmd {
        case PxcFrame.channelCarCtrl:
            logLine("[\(tag)] bike selects CAR_CTRL (0x10000) -> 0x10001")
            try PxcFrame(frame.cmd + 1).write(to: sock)
            startHeartbeat(sock, "CAR_CTRL", gen)

        case PxcFrame.channelCarData:
            logLine("[\(tag)] bike selects CAR_DATA (0x20000) -> 0x20001")
            try PxcFrame(frame.cmd + 1).write(to: sock)
            startHeartbeat(sock, "CAR_DATA", gen)

        case PxcFrame.clientInfo:
            try onClientInfo(tag, frame, sock)

        case PxcFrame.querySpeed:
            logLine("[\(tag)] QUERY_SPEED \(frame.payload.asText) -> 0x10691")
            try PxcFrame(frame.cmd + 1).write(to: sock)

        case PxcFrame.checkSn:
            try onCheckSn(tag, frame, sock)

        case PxcFrame.heartbeat:
            heartbeatsSeen += 1
            if heartbeatsSeen <= 3 || heartbeatsSeen % 30 == 0 {
                logLine("[\(tag)] heartbeat from the bike #\(heartbeatsSeen) -> 0x70000001")
            }
            try PxcFrame(PxcFrame.heartbeatAck).write(to: sock)

        case PxcFrame.heartbeatAck, PxcFrame.checkSnResult + 1:
            break

        case PxcFrame.huTimeSync:
            timeSyncSeen += 1
            if timeSyncSeen <= 2 || timeSyncSeen % 30 == 0 {
                logLine("[\(tag)] HU_TIME_SYNC #\(timeSyncSeen) len=\(frame.payload.count) -> 0x10601")
            }
            try PxcFrame(frame.cmd + 1, HuTimeSync.ack(for: frame.payload)).write(to: sock)

        default:
            // General rule of the protocol: answer = empty cmd+1. Newer displays do not
            // open the video ports until every notification has been confirmed.
            let text = String(frame.payload.asText.prefix(300))
            logLine("[\(tag)] ctrl \(hex(frame.cmd)) len=\(frame.payload.count) \(text) -> \(hex(frame.cmd + 1)) (empty)")
            try PxcFrame(frame.cmd + 1).write(to: sock)
        }
    }

    private func onClientInfo(_ tag: String, _ frame: PxcFrame, _ sock: TcpSocket) throws {
        let text = frame.payload.asText
        logLine("[\(tag)] *** CLIENT_INFO from the bike *** \(text)")
        var info: [String: Any] = [:]
        if let parsed = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any] {
            info = parsed
        } else {
            logLine("[\(tag)] note: CLIENT_INFO is not valid JSON, answering anyway")
        }
        let huid = (info["HUID"] as? String) ?? (info["huid"] as? String) ?? ""
        let sdk = (info["sdkVersion"] as? String) ?? ""
        logLine("[\(tag)] HUID=\(huid) HUName=\(info["HUName"] as? String ?? "") sdk=\(sdk) channel=\(info["channel"] ?? "")")

        let supportFunction = (huid.hasPrefix("CRCP") || sdk.hasPrefix("0.9.23") || sdk.hasPrefix("1.")) ? 128 : 0
        let signed = huid.isEmpty ? "" : RsaKeys.shared.signHuid(huid)
        if !huid.isEmpty && signed.isEmpty {
            logLine("[\(tag)] !! could not sign the HUID with RSA")
        }

        // Same keys and same order as the answer of the Android app.
        let fields: [(String, String)] = [
            ("pxcVersion", quoted("1.0.2")),
            ("phoneUUID", quoted(phoneUuid)),
            ("phoneBrand", quoted("samsung")),
            ("phoneModel", quoted("SM-G991B")),
            ("phoneOsVersion", quoted("35")),
            ("phoneOs", quoted("Android")),
            ("package", quoted(BikeLink.spoofedPackage)),
            ("versionCode", "126"),
            ("token", "0"),
            ("pubkey", quoted(RsaKeys.shared.publicKeyBase64)),
            ("encryptedHUID", quoted(signed)),
            ("bluetoothName", quoted("OpenCfMoto")),
            ("supportH264IFrame", "true"),
            ("supportFunction", String(supportFunction)),
            ("supportSyncCorrectTime", "false"),
            ("appVersionFingerPrint", quoted("opencfmoto-poc")),
        ]
        let json = "{" + fields.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}"
        logLine("[\(tag)] -> answer CLIENT_INFO (0x10011) \(json.prefix(160))…")
        try PxcFrame(PxcFrame.clientInfoReply, text: json).write(to: sock)
        status(tr("Signing in …"))
    }

    private func onCheckSn(_ tag: String, _ frame: PxcFrame, _ sock: TcpSocket) throws {
        let text = frame.payload.asText
        logLine("[\(tag)] CHECK_SN from the bike: \(text)")
        var sn = ""
        if let parsed = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any] {
            sn = (parsed["sn"] as? String) ?? ""
        }
        try PxcFrame(frame.cmd + 1).write(to: sock)
        let result = "{\"isOk\":true,\"errCode\":0,\"errMsg\":\"\",\"id\":\(quoted(sn)),\"client_set\":\"easy_conn\"}"
        logLine("[\(tag)] -> CHECK_SN_RESULT \(result)")
        try PxcFrame(PxcFrame.checkSnResult, text: result).write(to: sock)
    }

    /// Some displays send no heartbeats of their own and cut everything after about 7 s of silence,
    /// so the phone sends 0x70000000 every 2 s on each control connection.
    private func startHeartbeat(_ sock: TcpSocket, _ label: String, _ gen: Int) {
        Thread.detachNewThread { [weak self] in
            var beats = 0
            while let self = self, self.alive(gen), !sock.isClosed {
                Thread.sleep(forTimeInterval: 2.0)
                if !self.alive(gen) || sock.isClosed { break }
                do {
                    try PxcFrame(PxcFrame.heartbeat).write(to: sock)
                    beats += 1
                    if beats <= 2 || beats % 30 == 0 {
                        logLine("[HEARTBEAT] -> \(label) #\(beats)")
                    }
                } catch {
                    logLine("[HEARTBEAT] \(label): not sent (\(error))")
                    break
                }
            }
        }
    }

    private func quoted(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "/": out += "\\/"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }

    // MARK: - Video plane (10921 control, 10920 data)

    private func sendReq(_ sock: TcpSocket, _ cmdType: Int, _ body: Data = Data()) throws {
        var d = Data(capacity: 8 + body.count)
        d.appendLE16(UInt16(truncatingIfNeeded: cmdType))
        d.appendLE16(UInt16(truncatingIfNeeded: body.count))
        d.appendLE32(0)
        d.append(body)
        try sock.writeAll(d)
    }

    private func handleMedia(_ tag: String, _ cmdType: Int, _ body: Data, _ sock: TcpSocket) throws {
        switch cmdType {
        case 16: // REQ_RV_CONFIG_CAPTURE
            let w = body.count >= 2 ? Int(body.le16(0)) : 0
            let h = body.count >= 4 ? Int(body.le16(2)) : 0
            let fps = body.count >= 8 ? Int(body.le32(4)) : 0
            let wantEncoder = body.count >= 12 ? body.le32(8) : 2
            let ext: UInt8 = body.count >= 30 ? body[body.startIndex + 29] : 0
            logLine("[\(tag)] *** CONFIG_CAPTURE: bike requests \(w)x\(h) fps=\(fps) encoder=\(wantEncoder) ext=\(ext) len=\(body.count) ***")
            if w >= 16 && h >= 16 {
                negW = w & 0xFFF0
                negH = h & 0xFFF0
            }
            var reply = Data()
            reply.appendLE32(wantEncoder == 0 ? 2 : wantEncoder)
            reply.appendLE16(UInt16(negW))
            reply.appendLE16(UInt16(negH))
            reply.append(ext)
            logLine("[\(tag)] -> answer 17: \(negW)x\(negH)")
            try sendReq(sock, 17, reply)

        case 48: // REQ_GET_VERSION
            logLine("[\(tag)] GET_VERSION -> 49")
            var v = Data()
            v.appendLE32(3)
            v.appendLE32(1)
            try sendReq(sock, 49, v)

        case 64: // REQ_HEARTBEAT
            try sendReq(sock, 65)

        case 96: // REQ_CONFIGCAPTUREREXTEND
            logLine("[\(tag)] CONFIG_EXTEND len=\(body.count) \(body.asText.prefix(160)) -> 97")
            try sendReq(sock, 97, Data("{\"state\":0}".utf8))

        case 128: // REQ_START_H264
            logLine("[\(tag)] START_H264 len=\(body.count) -> 129")
            try sendReq(sock, 129)

        case 112: // REQ_RV_DATA_START
            logLine("[\(tag)] *** DATA_START: bike wants video \(negW)x\(negH) ***")
            startVideo()
            try sendReq(sock, 113)

        case 114: // REQ_RV_DATA_NEXT: one frame, raw: [size i32 LE][H.264 Annex-B]
            if encoder == nil || pattern == nil { startVideo() }
            var repeated = false
            var next = encoder?.nextFrame(timeoutMs: 1200)
            if next == nil, let key = encoder?.lastKeyframe {
                // The encoder delivered nothing in time (happens when switching between foreground and
                // background). The last key frame is repeated so the bike is not kept waiting,
                // and the next thing sent is another key frame.
                next = key
                repeated = true
                encoder?.restartStream()
                framesRepeated += 1
                if framesRepeated <= 3 || framesRepeated % 50 == 0 {
                    logLine("[\(tag)] no new frame, repeating the last one (#\(framesRepeated))")
                }
            }
            guard let frame = next else {
                logLine("[\(tag)] DATA_NEXT: no frame ready")
                return
            }
            var d = Data(capacity: 4 + frame.count)
            d.appendLE32(UInt32(frame.count))
            d.append(frame)
            try sock.writeAll(d)
            framesSent += 1
            onFrameSent?(repeated)
            lastFrameTime = Date().timeIntervalSinceReferenceDate
            if framesSent == 1 {
                logLine("[\(tag)] *** FIRST FRAME SENT: please look at the display ***")
                status(tr("Sending picture"))
            }
            if framesSent <= 5 || framesSent % 100 == 0 {
                logLine("[\(tag)] frame #\(framesSent) sent (\(frame.count) bytes)")
            }

        case 32: // touch on the display (touch displays only)
            touchSeen += 1
            if touchSeen <= 5 || touchSeen % 50 == 0 {
                logLine("[\(tag)] touch #\(touchSeen) \(body.hexPrefix(18))")
            }

        default:
            logLine("[\(tag)] unknown video command \(cmdType) len=\(body.count) \(body.hexPrefix(32))")
        }
    }

    private func startVideo() {
        lock.lock()
        defer { lock.unlock() }
        if !running { return }
        if let e = encoder, e.width == negW, e.height == negH {
            e.restartStream()
            if pattern != nil { return }
        } else {
            pattern?.stop()
            encoder?.stop()
            pattern = nil
            encoder = nil
        }

        let fps = targetFps
        guard let enc = encoder ?? H264Encoder(width: negW, height: negH, fps: fps, bitrate: bitrate) else {
            logLine("!! could not start the video encoder")
            return
        }
        let pat = sourceFactory(negW, negH, fps) { [weak enc] buffer in
            enc?.encode(buffer)
        }
        encoder = enc
        pattern = pat
        enc.restartStream()
        pat.start()
        logLine("[VIDEO] frame source (\(role)) started \(negW)x\(negH)")
    }

    /// The app came back to the front: restore the hardware encoder if needed.
    func appBecameActive() {
        lock.lock()
        let enc = encoder
        lock.unlock()
        enc?.preferHardware()
    }

    /// Waits at most `seconds` and stops as soon as the Wi-Fi changes and an address is available.
    /// Without Wi-Fi it only checks every second for up to five minutes instead of calling into the void.
    private func waitForBikeWifi(_ gen: Int, seconds: TimeInterval) -> Bool {
        func current() -> String? { wifiInterfaces().first { $0.iface == "en0" }?.ip }
        // The simulated display runs over loopback, where there is no Wi-Fi to watch.
        if bikeIp.hasPrefix("127.") {
            Thread.sleep(forTimeInterval: seconds)
            return false
        }
        let before = current()
        if before == nil { logLine("[WIFI] no Wi-Fi, waiting for the bike") }
        let start = Date()
        while alive(gen) {
            let waited = Date().timeIntervalSince(start)
            if waited >= (before == nil ? 300 : seconds) { return false }
            Thread.sleep(forTimeInterval: before == nil ? 1 : 0.5)
            if let now = current(), now != before {
                logLine("[WIFI] connected after \(Int(Date().timeIntervalSince(start))) s, calling the bike")
                return true
            }
        }
        return false
    }

    /// If the bike's Wi-Fi dropped and came back, the iPhone may have another IP: it is updated
    /// so the probe leaves through the right network.
    private func refreshAddresses() {
        let interfaces = wifiInterfaces()
        guard let wifi = interfaces.first(where: { $0.iface == "en0" }) ?? interfaces.first else { return }
        lock.lock()
        let changed = wifi.ip != myIp
        if changed {
            myIp = wifi.ip
            if !manualBike { bikeIp = wifi.gateway }
        }
        let ip = myIp
        let bike = bikeIp
        lock.unlock()
        if changed { logLine("[RECONNECT] new iPhone IP \(ip), bike at \(bike)") }
    }

    /// State of the link for the diagnostics page.
    struct Stats {
        var running = false
        var accepted = false
        var connections = 0
        var framesSent = 0
        var framesRepeated = 0
        var lastFrameAge: Double?
        var encoded = 0
        var encoderFailures = 0
        var backend = "-"
        var size = "-"
        var reconnectAttempts = 0
    }

    func stats() -> Stats {
        var s = Stats()
        lock.lock()
        s.running = running
        s.accepted = probed
        s.connections = clients.count
        s.framesSent = framesSent
        s.framesRepeated = framesRepeated
        s.lastFrameAge = lastFrameTime > 0 ? Date().timeIntervalSinceReferenceDate - lastFrameTime : nil
        s.size = "\(negW)×\(negH)"
        s.reconnectAttempts = reconnectAttempts
        let enc = encoder
        lock.unlock()
        s.encoded = enc?.encodedFrames ?? 0
        s.encoderFailures = enc?.errorCount ?? 0
        s.backend = enc?.backend ?? "-"
        return s
    }

    // MARK: - Periodic status

    private func statusLoop(_ gen: Int) {
        var i = 0
        while alive(gen) {
            Thread.sleep(forTimeInterval: 5.0)
            if !alive(gen) { break }
            i += 1
            lock.lock()
            let n = clients.count
            lock.unlock()
            let enc = encoder
            let state = stateProvider?() ?? "-"
            let encoded = enc?.encodedFrames ?? 0
            let failures = enc?.errorCount ?? 0
            let backend = enc?.backend ?? "-"
            // Only once a minute while waiting, otherwise the log fills up.
            if n == 0, i % 12 != 0 { continue }
            logLine("status #\(i): app=\(state) accepted=\(probed ? "ja" : "no") connections=\(n) sent=\(framesSent) repeated=\(framesRepeated) encoded=\(encoded) failures=\(failures) encoder=\(backend)")
        }
    }
}
