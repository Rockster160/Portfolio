import AVFoundation
import CoreBluetooth
import UIKit
#if targetEnvironment(macCatalyst)
import CoreAudio
import IOKit
import IOKit.ps
#endif

/// Reports this device's battery and charging state, and (as a feature of its own, since it needs
/// the Bluetooth permission) the accessories it can see. Sends on change, never on a timer: a level
/// step, plug in, unplug, Low Power Mode, an accessory connecting, headphones becoming the sound
/// output, or the app coming to the front.
///
/// Each reading is filed under a fixed name the dashboard knows (`phone`, `ipad`, `mac`,
/// `airpods`, `pencil`, `trackpad`, ...), so the same accessory read on the Mac one day and the
/// iPad the next lands in one place.
final class BatteryMonitor: NSObject {
  static let shared = BatteryMonitor()

  private var observers: [NSObjectProtocol] = []
  private var central: CBCentralManager?
  private var peripherals: [UUID: CBPeripheral] = [:]
  private var lastSent: (level: Int, state: String)?
  private var lastAccessories: [String: Int] = [:]
  private let airPods = AirPodsListener()

  func start() {
    guard observers.isEmpty else { return }
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
      self?.report()
    })
    #if targetEnvironment(macCatalyst)
    // macOS also announces new time-remaining estimates, every minute or so on battery; only a
    // reading that actually moved is worth listening for accessories.
    MacPower.shared.start { [weak self] in
      if self?.report() == true { self?.readAccessories() }
    }
    #else
    UIDevice.current.isBatteryMonitoringEnabled = true
    for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.report() })
    }
    #endif
    report(force: true)
  }

  func stop() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    #if targetEnvironment(macCatalyst)
    MacPower.shared.stop()
    #else
    UIDevice.current.isBatteryMonitoringEnabled = false
    #endif
  }

  /// Creating the manager is what asks for the Bluetooth permission, so it only happens once the
  /// accessories feature is switched on.
  func startAccessories() {
    guard central == nil else { return }
    central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    HeadphonesOutput.shared.start { [weak self] in self?.readAccessories() }
    #if targetEnvironment(macCatalyst)
    MacAccessories.shared.start { [weak self] in self?.readAccessories() }
    #endif
  }

  func stopAccessories() {
    peripherals.values.forEach { central?.cancelPeripheralConnection($0) }
    central = nil
    peripherals = [:]
    airPods.stop()
    HeadphonesOutput.shared.stop()
    #if targetEnvironment(macCatalyst)
    MacAccessories.shared.stop()
    #endif
  }

  /// Bluetooth's answer, for switching the feature on: asks once, then reports what iOS decided.
  func requestBluetooth() async -> Bool {
    if CBCentralManager.authorization == .allowedAlways { return true }
    guard CBCentralManager.authorization == .notDetermined else { return false }
    startAccessories()
    for _ in 0..<600 where CBCentralManager.authorization == .notDetermined {
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return CBCentralManager.authorization == .allowedAlways
  }

  /// A reading asked for by a shortcut, whether or not the battery feature is watching.
  func sendNow() {
    #if !targetEnvironment(macCatalyst)
    UIDevice.current.isBatteryMonitoringEnabled = true
    #endif
    report(force: true)
    readAccessories()
  }

  /// True when a reading went out.
  @discardableResult
  func report(force: Bool = false) -> Bool {
    guard let reading = ownReading() else { return false }
    // Level changes in 1% steps; only a whole-percent change or a plug event is worth a send.
    if !force, let lastSent, lastSent.level == reading.level, lastSent.state == reading.state { return false }
    lastSent = (reading.level, reading.state)
    Task { @MainActor in
      let kind = DeviceKind.current
      self.send(device: kind.batteryKey, name: DeviceKind.deviceName, level: reading.level, state: reading.state, extra: [
        "low_power": .bool(ProcessInfo.processInfo.isLowPowerModeEnabled),
      ])
    }
    return true
  }

  /// Everything this device can read of its accessories, now. Each sends only when its level moved.
  func readAccessories() {
    guard central != nil else { return }
    #if targetEnvironment(macCatalyst)
    for accessory in MacAccessories.shared.read() {
      accessoryRead(name: accessory.name, level: accessory.level)
    }
    #endif
    for peripheral in peripherals.values where peripheral.state == .connected {
      peripheral.discoverServices([Self.batteryService])
    }
    airPods.listen(in: central) { [weak self] reading in
      self?.accessoryRead(name: "AirPods", level: reading.level, extra: reading.detail, charging: reading.charging)
    }
  }

  private func ownReading() -> (level: Int, state: String)? {
    #if targetEnvironment(macCatalyst)
    return MacPower.shared.reading()
    #else
    let raw = UIDevice.current.batteryLevel
    guard raw >= 0 else { return nil }
    let state: String
    switch UIDevice.current.batteryState {
    case .charging: state = "charging"
    case .full: state = "full"
    case .unplugged: state = "unplugged"
    default: state = "unknown"
    }
    return (Int((raw * 100).rounded()), state)
    #endif
  }

  private func accessoryRead(name: String, level: Int, extra: [String: JSONValue] = [:], charging: Bool? = nil) {
    let key = Self.accessoryKey(name)
    guard lastAccessories[key] != level else { return }
    lastAccessories[key] = level
    let state = charging.map { $0 ? "charging" : "unplugged" } ?? "unknown"
    send(device: key, name: name, level: level, state: state, extra: extra)
  }

  /// The dashboard's fixed names for Apple's accessories, so "Rocco's AirPods Pro" and "AirPods"
  /// are one row; anything else goes by its own name.
  static func accessoryKey(_ name: String) -> String {
    let lowered = name.lowercased()
    for key in ["airpods", "pencil", "trackpad", "keyboard", "mouse"] where lowered.contains(key) {
      return key
    }
    return lowered.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "_")
  }

  private func send(device: String, name: String, level: Int, state: String, extra: [String: JSONValue] = [:]) {
    // On from the first launch, before anyone has signed in; a reading then has nowhere to go.
    guard Session.isSignedIn else { return }
    var data: [String: JSONValue] = [
      "device": .string(device),
      "name": .string(name),
      "level": .number(Double(level)),
      "state": .string(state),
    ]
    // An accessory that can't say whether it's charging leaves it out, rather than claiming it isn't.
    if state != "unknown" { data["charging"] = .bool(state == "charging" || state == "full") }
    extra.forEach { data[$0.key] = $0.value }
    // One reading per device waits at a time, so the phone's and an accessory's don't replace each other.
    Outbox.replace(with: OutboxItem(kind: .trigger, key: "ios_battery", data: .object(data), source: "battery")) {
      $0.source == "battery" && $0.data?.object?["device"] == .string(device)
    }
    Task { await Outbox.flush() }
  }
}

extension BatteryMonitor: CBCentralManagerDelegate, CBPeripheralDelegate {
  fileprivate static let batteryService = CBUUID(string: "180F")
  private static let batteryLevel = CBUUID(string: "2A19")

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    guard central.state == .poweredOn else { return }
    for peripheral in central.retrieveConnectedPeripherals(withServices: [Self.batteryService]) {
      watch(peripheral, in: central)
    }
    #if !targetEnvironment(macCatalyst)
    // An accessory that connects later, like a Pencil attached to the iPad, is heard as it does.
    central.registerForConnectionEvents(options: [.serviceUUIDs: [Self.batteryService]])
    #endif
    readAccessories()
  }

  #if !targetEnvironment(macCatalyst)
  func centralManager(_ central: CBCentralManager, connectionEventDidOccur event: CBConnectionEvent, for peripheral: CBPeripheral) {
    guard event == .peerConnected else { return }
    watch(peripheral, in: central)
  }
  #endif

  private func watch(_ peripheral: CBPeripheral, in central: CBCentralManager) {
    peripherals[peripheral.identifier] = peripheral
    peripheral.delegate = self
    central.connect(peripheral)
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    peripheral.discoverServices([Self.batteryService])
  }

  func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
    airPods.heard(advertisementData, rssi: rssi.intValue)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    for service in peripheral.services ?? [] where service.uuid == Self.batteryService {
      peripheral.discoverCharacteristics([Self.batteryLevel], for: service)
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    for characteristic in service.characteristics ?? [] where characteristic.uuid == Self.batteryLevel {
      peripheral.readValue(for: characteristic)
      if characteristic.properties.contains(.notify) { peripheral.setNotifyValue(true, for: characteristic) }
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard let byte = characteristic.value?.first else { return }
    accessoryRead(name: peripheral.name ?? "Accessory", level: Int(byte))
  }
}

/// AirPods' battery from the status they broadcast to nearby Apple devices, which is how the
/// battery popup knows it. No app can ask AirPods for their level, but anything listening can hear
/// this. It's in steps of ten percent, and it carries no name, so the nearest pair heard wins.
///
/// It listens for a few seconds at a time, when something has just happened, never continuously.
final class AirPodsListener {
  struct Reading {
    var level: Int
    var charging: Bool
    var detail: [String: JSONValue]
  }

  private static let window: TimeInterval = 8
  /// Quieter than this is a pair across the room, or someone else's.
  private static let nearest = -70

  private weak var central: CBCentralManager?
  private var best: (rssi: Int, reading: Reading)?
  private var done: ((Reading) -> Void)?
  private var listening = false

  func listen(in central: CBCentralManager?, done: @escaping (Reading) -> Void) {
    guard let central, central.state == .poweredOn, !listening else { return }
    self.central = central
    self.done = done
    best = nil
    listening = true
    central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.window) { [weak self] in self?.finish() }
  }

  func stop() {
    if listening { central?.stopScan() }
    listening = false
  }

  func heard(_ advertisement: [String: Any], rssi: Int) {
    guard listening, rssi >= Self.nearest, rssi < 0,
          let data = advertisement[CBAdvertisementDataManufacturerDataKey] as? Data,
          let reading = Self.decode(data) else { return }
    if best == nil || rssi > best!.rssi { best = (rssi, reading) }
  }

  private func finish() {
    stop()
    if let best { done?(best.reading) }
    done = nil
  }

  /// Apple's proximity pairing message: company 0x004C, type 0x07, then a model, a status byte
  /// whose flag says which pod is which, the two pods' levels as nibbles, and a byte of charging
  /// flags beside the case's level. A level of 15 means that part isn't there.
  static func decode(_ data: Data) -> Reading? {
    let bytes = [UInt8](data)
    guard bytes.count >= 10, bytes[0] == 0x4C, bytes[1] == 0x00, bytes[2] == 0x07 else { return nil }
    let status = bytes[7]
    let pods = bytes[8]
    let flags = bytes[9]
    let flipped = (status >> 4) & 0x02 == 0
    let left = Int(flipped ? pods >> 4 : pods & 0x0F)
    let right = Int(flipped ? pods & 0x0F : pods >> 4)
    let caseLevel = Int(flags & 0x0F)
    let charging = flags >> 4
    func percent(_ nibble: Int) -> Int? { nibble <= 10 ? nibble * 10 : nil }
    let podLevels = [percent(left), percent(right)].compactMap { $0 }
    guard let level = podLevels.min() else { return nil }
    var detail: [String: JSONValue] = [:]
    if let value = percent(left) { detail["left"] = .number(Double(value)) }
    if let value = percent(right) { detail["right"] = .number(Double(value)) }
    if let value = percent(caseLevel) { detail["case"] = .number(Double(value)) }
    detail["case_charging"] = .bool(charging & 0x04 != 0)
    return Reading(level: level, charging: charging & 0x03 != 0, detail: detail)
  }
}

/// The sound output switching to Bluetooth headphones: the moment AirPods go in, when they're out
/// of the case and broadcasting their levels. The system announces the switch either way, so
/// hearing about it costs nothing; only the few seconds of listening that follow do.
final class HeadphonesOutput {
  static let shared = HeadphonesOutput()

  private var changed: (() -> Void)?
  #if targetEnvironment(macCatalyst)
  private static let defaultOutput = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultOutputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )
  private var listener: AudioObjectPropertyListenerBlock?
  #else
  private var observer: NSObjectProtocol?
  #endif

  func start(_ changed: @escaping () -> Void) {
    self.changed = changed
    #if targetEnvironment(macCatalyst)
    guard listener == nil else { return }
    let listener: AudioObjectPropertyListenerBlock = { _, _ in
      if HeadphonesOutput.bluetooth() { HeadphonesOutput.shared.changed?() }
    }
    var address = Self.defaultOutput
    AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
    self.listener = listener
    #else
    guard observer == nil else { return }
    let name = AVAudioSession.routeChangeNotification
    observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
      guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
            AVAudioSession.RouteChangeReason(rawValue: raw) == .newDeviceAvailable,
            HeadphonesOutput.bluetooth() else { return }
      HeadphonesOutput.shared.changed?()
    }
    #endif
  }

  func stop() {
    #if targetEnvironment(macCatalyst)
    if let listener {
      var address = Self.defaultOutput
      AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
    }
    listener = nil
    #else
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    #endif
    changed = nil
  }

  private static func bluetooth() -> Bool {
    #if targetEnvironment(macCatalyst)
    var address = defaultOutput
    var device = AudioObjectID(0)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr else { return false }
    var transport = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyTransportType,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var type: UInt32 = 0
    size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(device, &transport, 0, nil, &size, &type) == noErr else { return false }
    return type == kAudioDeviceTransportTypeBluetooth || type == kAudioDeviceTransportTypeBluetoothLE
    #else
    let wireless: [AVAudioSession.Port] = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
    return AVAudioSession.sharedInstance().currentRoute.outputs.contains { wireless.contains($0.portType) }
    #endif
  }
}

#if targetEnvironment(macCatalyst)
/// The Mac's own battery, from IOKit, and the event macOS sends when it changes. A Mac with no
/// battery has nothing to read, and sends nothing.
final class MacPower {
  static let shared = MacPower()

  private var source: CFRunLoopSource?
  private var changed: (() -> Void)?

  func start(_ changed: @escaping () -> Void) {
    self.changed = changed
    guard source == nil else { return }
    source = IOPSNotificationCreateRunLoopSource({ _ in MacPower.shared.changed?() }, nil)?.takeRetainedValue()
    if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
  }

  func stop() {
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
    source = nil
    changed = nil
  }

  func reading() -> (level: Int, state: String)? {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
    for source in sources {
      guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
            description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            let current = description[kIOPSCurrentCapacityKey] as? Int,
            let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
      let level = Int((Double(current) / Double(maximum) * 100).rounded())
      let onPower = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
      let state: String
      if description[kIOPSIsChargingKey] as? Bool == true {
        state = "charging"
      } else if onPower {
        state = "full"
      } else {
        state = "unplugged"
      }
      return (level, state)
    }
    return nil
  }
}

/// Apple's Bluetooth trackpads, keyboards and mice, which macOS keeps a battery level for in the
/// I/O Registry. Read again whenever one connects or disconnects, and when the Mac's own battery
/// changes, since an accessory's level has no event of its own.
final class MacAccessories {
  static let shared = MacAccessories()
  private static let serviceClass = "AppleDeviceManagementHIDEventService"

  private var port: IONotificationPortRef?
  private var iterators: [io_iterator_t] = []
  private var changed: (() -> Void)?

  func start(_ changed: @escaping () -> Void) {
    self.changed = changed
    guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
    self.port = port
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
    let callback: IOServiceMatchingCallback = { _, iterator in
      MacAccessories.drain(iterator)
      MacAccessories.shared.changed?()
    }
    for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
      var iterator: io_iterator_t = 0
      IOServiceAddMatchingNotification(port, type, IOServiceMatching(Self.serviceClass), callback, nil, &iterator)
      // Nothing more is heard until the first batch is read off.
      Self.drain(iterator)
      iterators.append(iterator)
    }
  }

  func stop() {
    iterators.forEach { IOObjectRelease($0) }
    iterators = []
    if let port { IONotificationPortDestroy(port) }
    port = nil
    changed = nil
  }

  func read() -> [(name: String, level: Int)] {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(Self.serviceClass), &iterator) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(iterator) }
    var found: [(name: String, level: Int)] = []
    var service = IOIteratorNext(iterator)
    while service != 0 {
      defer {
        IOObjectRelease(service)
        service = IOIteratorNext(iterator)
      }
      guard let level = Self.property(service, "BatteryPercent") as? Int,
            let name = Self.property(service, "Product") as? String else { continue }
      found.append((name, level))
    }
    return found
  }

  private static func property(_ service: io_object_t, _ key: String) -> Any? {
    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
  }

  private static func drain(_ iterator: io_iterator_t) {
    var service = IOIteratorNext(iterator)
    while service != 0 {
      IOObjectRelease(service)
      service = IOIteratorNext(iterator)
    }
  }
}
#endif
