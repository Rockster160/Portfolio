import CoreBluetooth
import Foundation

/// The Phomemo label printer beside this device, over Bluetooth LE. A QR label's card in the thread
/// asks for it through the bridge: whether it can be reached, to go and find it, and to print a job
/// the server built. The bytes are the server's (LabelPrinter::Job); this only streams them the
/// way the printer's own app does and waits for the printer to say the page is done.
///
/// The printer takes one connection at a time and stops advertising while it has one, so it can't
/// be found while its own app on another device is holding it.
final class LabelPrinter: NSObject {
  static let shared = LabelPrinter()

  enum State: String {
    case connected
    case searching
    case printing
    case disconnected
    case bluetoothOff = "bluetooth_off"
    case unauthorized
  }

  struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  private static let service = CBUUID(string: "FF00")
  private static let writeCharacteristic = CBUUID(string: "FF02")
  private static let notifyCharacteristic = CBUUID(string: "FF03")
  /// The size the printer's own app writes in, a little apart, so its buffer keeps up.
  private static let chunkSize = 182
  private static let chunkPause: UInt64 = 25_000_000

  private var central: CBCentralManager?
  private var peripheral: CBPeripheral?
  private var writer: CBCharacteristic?
  private var state: State = .disconnected
  /// What the printer has said since the last job began, read for its status replies.
  private var heard: [UInt8] = []

  var status: [String: Any] {
    var status: [String: Any] = ["state": state.rawValue]
    if let name = peripheral?.name { status["name"] = name }
    return status
  }

  /// Looks for the printer for a few seconds and connects to it. Answers with how that went rather
  /// than failing, since "not found" is what the card shows as Reconnect.
  @MainActor
  func connect() async -> [String: Any] {
    if state == .connected || state == .printing { return status }
    guard await bluetoothReady() else { return status }

    change(to: .searching)
    central?.scanForPeripherals(withServices: nil)
    let ready = await wait(seconds: 8) { self.writer != nil ? true : nil }
    central?.stopScan()
    if ready == nil {
      if let peripheral { central?.cancelPeripheralConnection(peripheral) }
      forget()
      change(to: .disconnected)
    }
    return status
  }

  /// Sends one job and waits for the printer to finish the page.
  @MainActor
  func printJob(_ job: Data) async throws -> [String: Any] {
    guard state == .connected, let peripheral, let writer else {
      throw Failure("The label printer isn't connected.")
    }
    change(to: .printing)
    defer { if state == .printing { change(to: .connected) } }

    heard = []
    peripheral.writeValue(Data([0x1F, 0x11, 0x11]), for: writer, type: .withoutResponse)
    let paper = await wait(seconds: 1.5) { self.reply(0x06) }
    if paper == 0x88 { throw Failure("The label printer is out of labels.") }

    heard = []
    var offset = 0
    while offset < job.count {
      guard self.peripheral?.state == .connected else { throw Failure("The label printer disconnected.") }
      _ = await wait(seconds: 2) { peripheral.canSendWriteWithoutResponse ? true : nil }
      let chunk = job.subdata(in: offset..<min(offset + Self.chunkSize, job.count))
      peripheral.writeValue(chunk, for: writer, type: .withoutResponse)
      offset += chunk.count
      try? await Task.sleep(nanoseconds: Self.chunkPause)
    }

    // 1A 0F 0C is the page done; 1A 0B B8 the printer refusing it.
    let outcome = await wait(seconds: 30) { () -> UInt8? in
      if self.reply(0x0B) == 0xB8 { return 0xB8 }
      if self.reply(0x06) == 0x88 { return 0x88 }
      return self.reply(0x0F) == 0x0C ? 0x0C : nil
    }
    switch outcome {
    case 0x0C: return status
    case 0x88: throw Failure("The label printer ran out of labels.")
    case 0xB8: throw Failure("The label printer refused the label.")
    default:
      guard self.peripheral?.state == .connected else { throw Failure("The label printer disconnected.") }
      throw Failure("The label printer didn't say it finished.")
    }
  }

  /// The value of the printer's latest `1A <type> <value>` status reply, if it has sent one.
  private func reply(_ type: UInt8) -> UInt8? {
    var found: UInt8?
    var index = 0
    while index + 2 < heard.count {
      if heard[index] == 0x1A, heard[index + 1] == type { found = heard[index + 2] }
      index += 1
    }
    return found
  }

  /// Creating the manager is what asks for Bluetooth, so it's made the first time a card needs it.
  @MainActor
  private func bluetoothReady() async -> Bool {
    if central == nil {
      central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }
    _ = await wait(seconds: 30) { self.central?.state == .unknown || self.central?.state == .resetting ? nil : true }
    switch central?.state {
    case .poweredOn:
      return true
    case .unauthorized:
      change(to: .unauthorized)
    default:
      change(to: .bluetoothOff)
    }
    return false
  }

  /// Checks every 50ms while the main thread stays free for Bluetooth's callbacks.
  @MainActor
  private func wait<T>(seconds: Double, until check: () -> T?) async -> T? {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if let value = check() { return value }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return check()
  }

  private func forget() {
    peripheral = nil
    writer = nil
  }

  private func change(to next: State) {
    guard next != state else { return }
    state = next
    let detail = status
    Task { @MainActor in AppModel.shared.shell.emit("familiar:label-printer", detail: detail) }
  }

  /// The printer advertises as `Q` and its serial number (`Q198E4CE2760079`), or under its model.
  private static func isPrinter(_ name: String) -> Bool {
    if ["M110", "M120", "M220", "M221"].contains(where: name.hasPrefix) { return true }
    let serial = name.dropFirst()
    return name.hasPrefix("Q") && serial.count >= 10 && serial.allSatisfy { $0.isNumber || ("A"..."F").contains($0) }
  }
}

extension LabelPrinter: CBCentralManagerDelegate, CBPeripheralDelegate {
  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    guard central.state != .poweredOn, state != .searching else { return }
    forget()
    change(to: central.state == .unauthorized ? .unauthorized : .bluetoothOff)
  }

  func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                      advertisementData: [String: Any], rssi RSSI: NSNumber) {
    let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
    guard self.peripheral == nil, Self.isPrinter(name) else { return }
    central.stopScan()
    self.peripheral = peripheral
    peripheral.delegate = self
    central.connect(peripheral)
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    peripheral.discoverServices([Self.service])
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    forget()
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    guard peripheral == self.peripheral else { return }
    forget()
    if state != .searching { change(to: .disconnected) }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
      central?.cancelPeripheralConnection(peripheral)
      return
    }
    peripheral.discoverCharacteristics([Self.writeCharacteristic, Self.notifyCharacteristic], for: service)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    for characteristic in service.characteristics ?? [] where characteristic.uuid == Self.notifyCharacteristic {
      peripheral.setNotifyValue(true, for: characteristic)
    }
    guard let writer = service.characteristics?.first(where: { $0.uuid == Self.writeCharacteristic }) else { return }
    self.writer = writer
    change(to: .connected)
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard let value = characteristic.value else { return }
    heard.append(contentsOf: value)
    if heard.count > 256 { heard.removeFirst(heard.count - 256) }
  }
}
