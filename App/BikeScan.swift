// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreBluetooth
import SwiftUI

/// Checks whether the bike sends vehicle data over Bluetooth. It only listens and never writes.
@MainActor
final class BikeScan: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Found: Identifiable { var id: UUID; var name: String; var rssi: Int; var peripheral: CBPeripheral }

    @Published private(set) var found: [Found] = []
    @Published private(set) var running = false
    @Published private(set) var result: String?
    private var central: CBCentralManager?
    private var target: CBPeripheral?
    private var channels = 0, services = 0
    private var packets: [String: Int] = [:]

    func search() {
        found = []
        result = nil
        if let c = central { scan(c) } else { central = CBCentralManager(delegate: self, queue: .main) }
    }

    func stop() {
        central?.stopScan()
        if let t = target { central?.cancelPeripheralConnection(t) }
        target = nil
        running = false
    }

    private func scan(_ c: CBCentralManager) {
        guard c.state == .poweredOn else {
            result = c.state == .unauthorized ? tr("CFDash is not allowed to use Bluetooth. You can change that in the iPhone settings.") : c.state == .poweredOff ? tr("Bluetooth is switched off.") : nil
            return
        }
        c.scanForPeripherals(withServices: nil)
    }

    func inspect(_ f: Found) {
        guard let c = central else { return }
        c.stopScan()
        running = true
        result = nil
        channels = 0; services = 0; packets = [:]
        target = f.peripheral
        f.peripheral.delegate = self
        c.connect(f.peripheral)
        logLine("[BLUETOOTH] checking \(Self.masked(f.name))")
        Task {
            try? await Task.sleep(for: .seconds(25))
            guard running else { return }
            let n = packets.count
            result = services == 0 ? tr("No connection possible. The device is probably already connected to another phone or requires a sign-in.")
                : n == 0 ? tr("Found \(services) services and \(channels) data channels, but none of them sent anything. Without a sign-in the bike does not release ride data here.")
                : tr("\(n) of \(channels) data channels are sending. Please share the log so it can be checked what they contain.")
            logLine("[BLUETOOTH] \(result ?? "") \(packets.map { "\($0.key): \($0.value)" }.sorted().joined(separator: ", "))")
            stop()
        }
    }

    /// Digit runs in a name are often serial numbers and do not belong in the log.
    static func masked(_ s: String) -> String { s.replacingOccurrences(of: #"\d{4,}"#, with: "…", options: .regularExpression) }

    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) { MainActor.assumeIsolated { scan(c) } }

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData d: [String: Any], rssi: NSNumber) {
        MainActor.assumeIsolated {
            guard let name = p.name ?? d[CBAdvertisementDataLocalNameKey] as? String, !name.isEmpty, !found.contains(where: { $0.id == p.identifier }) else { return }
            found.append(Found(id: p.identifier, name: name, rssi: rssi.intValue, peripheral: p))
            found.sort { $0.rssi > $1.rssi }
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { MainActor.assumeIsolated { p.discoverServices(nil) } }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            services = p.services?.count ?? 0
            for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for c in s.characteristics ?? [] {
                logLine("[BLUETOOTH] service \(s.uuid) channel \(c.uuid) properties \(String(c.properties.rawValue, radix: 16))")
                guard !c.properties.isDisjoint(with: [.notify, .indicate]) else { continue }
                channels += 1
                p.setNotifyValue(true, for: c)
            }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let v = c.value else { return }
            let key = c.uuid.uuidString, n = packets[key, default: 0] + 1
            packets[key] = n
            if n <= 5 || n % 50 == 0 { logLine("[BLUETOOTH] \(key) #\(n): \(v.prefix(40).map { String(format: "%02x", $0) }.joined(separator: " "))") }
        }
    }
}

struct BikeScanView: View {
    @StateObject private var scan = BikeScan()

    var body: some View {
        List {
            Section {
                Text(tr("CFDash listens whether the bike sends rpm, tyre pressure or lean angle over Bluetooth. Nothing on the bike is changed."))
                if scan.running { HStack(spacing: 12) { ProgressView(); Text(tr("Listening for 25 seconds …")) } }
                if let r = scan.result { Text(r) }
            } footer: { Text(tr("Switch the ignition on, then tap the device with the name of your bike. It is at the top when you stand next to it.")) }
            Section(tr("Nearby devices")) {
                if scan.found.isEmpty { HStack(spacing: 12) { ProgressView(); Text(tr("Searching …")) } }
                ForEach(scan.found) { f in
                    Button { scan.inspect(f) } label: { LabeledContent(f.name, value: "\(f.rssi) dBm") }.foregroundStyle(.primary).disabled(scan.running)
                }
            }
        }
        .navigationTitle(tr("Look for vehicle data"))
        .onAppear { scan.search() }
        .onDisappear { scan.stop() }
    }
}
