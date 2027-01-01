import Combine
import CoreBluetooth
import Foundation

// CoreBluetooth delegates run on the main queue.
@MainActor final class Board: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    @Published private(set) var progress: String?
    @Published private(set) var field: Field?
    @Published private(set) var error: String?
    var busy: Bool { progress != nil }

    private var central: CBCentralManager?
    private var board: CBPeripheral?
    private var status: CBCharacteristic?
    private var stream: CBCharacteristic?
    private var baseline: Batch.Status?
    private var readRetries = 0
    private var after: TimeInterval?
    private var batch = Batch()
    private var job: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private let serviceID = CBUUID(string: "51b10001-8e4e-4b8a-9e0b-2a1d3c6f9d42")
    private let dataID = CBUUID(string: "51b10002-8e4e-4b8a-9e0b-2a1d3c6f9d42")
    private let statusID = CBUUID(string: "51b10004-8e4e-4b8a-9e0b-2a1d3c6f9d42")

    func clear() { stop(); field = nil }

    private var onFinish: ((Field?) -> Void)?

    func start(_ source: Source, completion: @escaping (Field?) -> Void) {
        guard !busy else { return }
        onFinish = completion
        field = nil
        error = nil
        progress = "Preparing…"
        switch source {
        case .replay:
            do {
                guard let url = Bundle.main.url(forResource: "Replay", withExtension: "bin") else { throw DrawError.incomplete }
                field = try Field(Data(contentsOf: url), source: "Recorded draw")
                stop()
            } catch { stop(error.localizedDescription) }
        case .shared:
            progress = "Waiting for a fresh draw…"
            job = Task {
                do {
                    try Task.checkCancellation()
                    let invited = try MembershipStore.read()
                    let membership = try invited ?? MembershipStore.guest()
                    let data: Data
                    do {
                        data = try await SharedKybos.draw(membership, guest: invited == nil)
                    } catch SharedError.revoked {
                        // Never spend a free draw implicitly or erase a newer invitation.
                        try Task.checkCancellation()
                        if try MembershipStore.read()?.token == membership.token {
                            try MembershipStore.forget()
                        }
                        throw SharedError.revoked
                    }
                    guard !Task.isCancelled else { return }
                    field = try Field(data, source: "Remote · " + membership.host)
                    stop()
                } catch { if !Task.isCancelled { stop(error.localizedDescription) } }
            }
        case .bluetooth:
            batch = Batch()
            progress = "Searching for QREG-2000…"
            central = CBCentralManager(delegate: self, queue: .main)
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                self?.stop("Timed out. Hold the QREG-2000 button for three seconds and try again.")
            }
        }
    }

    func stop(_ message: String? = nil) {
        timeout?.cancel()
        job?.cancel()
        if central?.isScanning == true { central?.stopScan() }
        board?.delegate = nil
        if let board { central?.cancelPeripheralConnection(board) }
        central?.delegate = nil
        board = nil
        central = nil
        status = nil
        stream = nil
        baseline = nil
        readRetries = 0
        after = nil
        error = message
        progress = nil
        let finish = onFinish
        onFinish = nil
        finish?(message == nil ? field : nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        switch central.state {
        case .poweredOn: central.scanForPeripherals(withServices: [serviceID])
        case .unknown, .resetting: break
        default: stop("Bluetooth unavailable. Check Bluetooth and app permissions.")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, board == nil else { return }
        central.stopScan()
        board = peripheral
        peripheral.delegate = self
        progress = "Connecting…"
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === board else { return }
        peripheral.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral === board { stop("Connection failed. Try again.") }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral === board { stop("QREG-2000 disconnected. Draw discarded.") }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === board else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            return stop("Missing Kybos service.")
        }
        peripheral.discoverCharacteristics([dataID, statusID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === board else { return }
        guard error == nil, let chars = service.characteristics,
              let data = chars.first(where: { $0.uuid == dataID }),
              let stat = chars.first(where: { $0.uuid == statusID }) else { return stop("Missing DATA or STAT.") }
        status = stat
        stream = data
        progress = "Checking QREG-2000 before drawing…"
        peripheral.readValue(for: stat)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === board else { return }
        if let error { return stop(error.localizedDescription) }
        if characteristic.isNotifying {
            progress = "Settling…"
            after = ProcessInfo.processInfo.systemUptime + 1.5
        } else if batch.data.count == Batch.size, let status {
            readRetries = 0
            peripheral.readValue(for: status)
        } else { stop("Stream interrupted.") }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === board else { return }
        guard error == nil, let value = characteristic.value else { return stop("Read failed.") }
        do {
            if characteristic.uuid == statusID {
                if let baseline {
                    field = try Field(batch.validated(value, since: baseline), source: "QREG-2000 · Bluetooth")
                    stop()
                } else if let stream {
                    baseline = try Batch.Status.checked(value)
                    peripheral.setNotifyValue(true, for: stream)
                } else { stop("Missing QREG-2000 data stream.") }
            } else if characteristic.uuid == dataID, let after, ProcessInfo.processInfo.systemUptime >= after {
                if try batch.receive(value) {
                    self.after = nil
                    progress = "Checking QREG-2000 health…"
                    peripheral.setNotifyValue(false, for: characteristic)
                } else {
                    progress = "Drawing · \(batch.data.count * 100 / Batch.size)%"
                }
            }
        } catch DrawError.invalidStatus where readRetries < 2 {
            // A long GATT read can span a status update. Only retry decoding errors.
            readRetries += 1
            peripheral.readValue(for: characteristic)
        } catch { stop(error.localizedDescription) }
    }
}

enum Source: String, CaseIterable {
    case bluetooth = "QREG-2000", shared = "Remote", replay = "Replay"
}
