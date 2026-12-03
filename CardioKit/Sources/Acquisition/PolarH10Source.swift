#if canImport(CoreBluetooth)
import CardioCore
import CoreBluetooth
import Foundation
import Synchronization

/// Polar H10 chest strap over Bluetooth LE, read directly with CoreBluetooth (no SDK):
/// heart rate and R-R intervals from the standard Heart Rate service, raw 130 Hz ECG from
/// Polar's PMD service. Nothing is paired in iOS Settings; the app finds the strap by scanning.
@MainActor
public final class PolarH10Source: ReferenceStrapSource {
    private let controller = PolarH10Controller()

    public init() {}

    public func connect(capture: StrapCapture) { controller.connect(capture: capture) }
    public func disconnect() { controller.disconnect() }
    public var status: StrapStatus { controller.status }
}

/// CoreBluetooth delegate. Every stored property except `statusBox` is touched only on `queue`
/// (CoreBluetooth calls the delegate methods there), hence `@unchecked Sendable`.
final class PolarH10Controller: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    // Instance constants: CBUUID is not Sendable, so it cannot be a static property in Swift 6.
    private let heartRateService = CBUUID(string: "180D")
    private let heartRateMeasurement = CBUUID(string: "2A37")
    private let pmdService = CBUUID(string: PolarPMD.serviceUUID)
    private let pmdControlPoint = CBUUID(string: PolarPMD.controlPointUUID)
    private let pmdData = CBUUID(string: PolarPMD.dataUUID)

    private let queue = DispatchQueue(label: "CanineCardio.PolarH10", qos: .userInitiated)
    private let statusBox = Mutex(StrapStatus())

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var capture: StrapCapture?
    private var wantConnected = false
    private var stopping = false
    private var controlPoint: CBCharacteristic?
    private var controlPointNotifying = false
    private var dataNotifying = false
    private var ecgStartSent = false
    private var frameErrorReported = false

    var status: StrapStatus { statusBox.withLock { $0 } }

    // MARK: - Commands (from the main actor)

    func connect(capture: StrapCapture) {
        queue.async { [self] in
            self.capture = capture
            wantConnected = true
            stopping = false
            if central == nil {
                // Creating the manager triggers the Bluetooth permission prompt on first use.
                central = CBCentralManager(delegate: self, queue: queue,
                                           options: [CBCentralManagerOptionShowPowerAlertKey: true])
                return
            }
            if let p = peripheral {
                if p.state == .connected {
                    ecgStartSent = false
                    setState(.connected)
                    startECGIfReady(p)
                } else {
                    setState(.connecting("Reconnecting…"))
                    central?.connect(p)
                }
            } else {
                startIfReady()
            }
        }
    }

    func disconnect() {
        queue.async { [self] in
            wantConnected = false
            central?.stopScan()
            setState(.disconnected)
            guard let p = peripheral else { return }
            if p.state == .connected, let cp = controlPoint, controlPointNotifying {
                // Stop the ECG stream first; the H10 otherwise keeps streaming. Drop the
                // connection when the write is acknowledged, or after a second regardless.
                stopping = true
                p.writeValue(Data(PolarPMD.stopECGCommand), for: cp, type: .withResponse)
                queue.asyncAfter(deadline: .now() + 1.0) { [self] in
                    if stopping { finishDisconnect() }
                }
            } else {
                finishDisconnect()
            }
        }
    }

    private func finishDisconnect() {
        stopping = false
        guard !wantConnected, let p = peripheral else { return }
        central?.cancelPeripheralConnection(p)
    }

    // MARK: - Status

    private func setState(_ state: StrapStatus.State) {
        statusBox.withLock { $0.state = state }
    }

    private func event(_ message: String) {
        capture?.reportEvent(message)
        NSLog("[PolarH10] %@", message)
    }

    private func startIfReady() {
        guard wantConnected, peripheral == nil, let central, central.state == .poweredOn else { return }
        // A strap already connected to this phone (e.g. by another app) is not advertising.
        if let p = central.retrieveConnectedPeripherals(withServices: [heartRateService])
            .first(where: { Self.isH10($0.name) }) {
            connectTo(p, name: p.name)
            return
        }
        setState(.searching)
        central.scanForPeripherals(withServices: [heartRateService], options: nil)
    }

    private static func isH10(_ name: String?) -> Bool { name?.hasPrefix("Polar H10") ?? false }

    private func connectTo(_ p: CBPeripheral, name: String?) {
        central?.stopScan()
        peripheral = p
        p.delegate = self
        statusBox.withLock {
            $0.deviceName = name ?? p.name ?? "Polar H10"
            $0.controlPointMessage = nil
            $0.state = .connecting("Connecting…")
        }
        central?.connect(p)
    }

    private func startECGIfReady(_ p: CBPeripheral) {
        guard !ecgStartSent, let cp = controlPoint, controlPointNotifying, dataNotifying else { return }
        ecgStartSent = true
        p.writeValue(Data(PolarPMD.startECGCommand()), for: cp, type: .withResponse)
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if peripheral == nil {
                startIfReady()
            } else if wantConnected, let p = peripheral, p.state != .connected {
                central.connect(p)
            }
        case .poweredOff:
            setState(.unavailable("Bluetooth is off. Turn it on in Control Centre or Settings."))
        case .unauthorized:
            setState(.unavailable("Bluetooth access is denied. Allow it in Settings › Privacy & Security › Bluetooth."))
        case .unsupported:
            setState(.unavailable("Bluetooth LE is not available on this device (the Simulator has none)."))
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        guard wantConnected, self.peripheral == nil, Self.isH10(name) else { return }
        connectTo(peripheral, name: name)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        controlPoint = nil
        controlPointNotifying = false
        dataNotifying = false
        ecgStartSent = false
        frameErrorReported = false
        setState(.connecting("Setting up streams…"))
        peripheral.discoverServices([heartRateService, pmdService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        event("Could not connect to the strap: \(error?.localizedDescription ?? "unknown error")")
        self.peripheral = nil
        queue.asyncAfter(deadline: .now() + 1) { [self] in startIfReady() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        controlPoint = nil
        controlPointNotifying = false
        dataNotifying = false
        if wantConnected {
            event("Strap connection lost\(error.map { ": \($0.localizedDescription)" } ?? ""). Reconnecting.")
            setState(.connecting("Connection lost, reconnecting…"))
            // A pending connect completes whenever the strap is back in range.
            central.connect(peripheral)
        } else {
            self.peripheral = nil
            setState(.disconnected)
        }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { event("Service discovery failed: \(error.localizedDescription)") }
        for s in peripheral.services ?? [] {
            switch s.uuid {
            case heartRateService:
                peripheral.discoverCharacteristics([heartRateMeasurement], for: s)
            case pmdService:
                peripheral.discoverCharacteristics([pmdControlPoint, pmdData], for: s)
            default:
                break
            }
        }
        if !(peripheral.services ?? []).contains(where: { $0.uuid == pmdService }) {
            event("The strap offers no PMD service, so raw ECG is unavailable (heart rate only).")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error { event("Characteristic discovery failed: \(error.localizedDescription)") }
        for c in service.characteristics ?? [] {
            if c.uuid == pmdControlPoint { controlPoint = c }
            if [heartRateMeasurement, pmdControlPoint, pmdData].contains(c.uuid) {
                peripheral.setNotifyValue(true, for: c)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if let error {
            let code = (error as? CBATTError)?.code
            if code == .insufficientAuthentication || code == .insufficientEncryption {
                event("The strap requires pairing. Accept the iOS pairing request, then reconnect.")
            } else {
                event("Could not subscribe to \(c.uuid): \(error.localizedDescription)")
            }
            return
        }
        switch c.uuid {
        case heartRateMeasurement where c.isNotifying:
            statusBox.withLock { if $0.state != .streaming { $0.state = .connected } }
        case pmdControlPoint:
            controlPointNotifying = c.isNotifying
        case pmdData:
            dataNotifying = c.isNotifying
        default:
            break
        }
        startECGIfReady(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        if stopping {
            finishDisconnect()
            return
        }
        if let error {
            let message = "ECG start command failed: \(error.localizedDescription)"
            statusBox.withLock { $0.controlPointMessage = message }
            event(message)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        let receivedAt = ProcessInfo.processInfo.systemUptime
        guard error == nil, let value = c.value, let capture else { return }
        let bytes = [UInt8](value)
        switch c.uuid {
        case heartRateMeasurement:
            if let m = HeartRateMeasurement.parse(bytes) { capture.appendHeartRate(m, receivedAt: receivedAt) }
        case pmdData:
            do {
                let f = try PolarPMD.parseECGFrame(bytes)
                capture.appendECG(sensorTimeNs: f.sensorTimeNs, samplesMicroV: f.samplesMicroV, receivedAt: receivedAt)
            } catch {
                if !frameErrorReported {
                    frameErrorReported = true
                    event("Unreadable PMD data frame (\(error), \(bytes.count) bytes).")
                }
            }
        case pmdControlPoint:
            guard let r = PolarPMD.ControlPointResponse.parse(bytes) else { return }
            statusBox.withLock { $0.controlPointMessage = r.description }
            if r.opCode == 0x02 {
                if r.measurementIsActive {
                    setState(.streaming)
                } else {
                    event(r.description)
                }
            }
        default:
            break
        }
    }
}
#endif
