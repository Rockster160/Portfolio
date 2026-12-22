import CoreLocation

/// Location from iOS itself: significant moves, visits (arrived / left), and your saved places as
/// monitored regions. Each invokes `ios_location`, timestamped when iOS saw it.
// Its state is only touched on the main thread, where the manager calls back.
final class LocationService: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
  static let shared = LocationService()

  let manager = CLLocationManager()
  private var lastSent: CLLocation?
  private var authorizationContinuation: CheckedContinuation<CLAuthorizationStatus, Never>?

  override init() {
    super.init()
    manager.delegate = self
    #if os(iOS)
    manager.pausesLocationUpdatesAutomatically = true
    manager.activityType = .other
    #endif
  }

  /// Whether location may be read at all. A Mac's one answer is Always; the phone's While Using is
  /// enough to start, with Always asked for next.
  static func allowed(_ status: CLAuthorizationStatus) -> Bool {
    #if os(iOS)
    return status == .authorizedAlways || status == .authorizedWhenInUse
    #else
    return status == .authorizedAlways
    #endif
  }

  /// iOS's first prompt never offers Always Allow. Asking for Always straight after "While Using"
  /// brings up its second one, "Change to Always Allow", and both answers are waited for so the page
  /// shows where it ended up. iOS shows that second prompt once per install and says nothing when it
  /// doesn't, hence the cap on the wait.
  func requestAlways() async -> CLAuthorizationStatus {
    if manager.authorizationStatus == .notDetermined {
      _ = await awaitAuthorization { self.manager.requestWhenInUseAuthorization() }
    }
    #if os(iOS)
    if manager.authorizationStatus == .authorizedWhenInUse {
      _ = await awaitAuthorization(timeout: 15) { self.manager.requestAlwaysAuthorization() }
    }
    #endif
    return manager.authorizationStatus
  }

  private func awaitAuthorization(timeout: TimeInterval? = nil, _ ask: @escaping () -> Void) async -> CLAuthorizationStatus {
    await withCheckedContinuation { continuation in
      authorizationContinuation = continuation
      ask()
      guard let timeout else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
        guard let self, let waiting = self.authorizationContinuation else { return }
        self.authorizationContinuation = nil
        waiting.resume(returning: self.manager.authorizationStatus)
      }
    }
  }

  func start() {
    let preferences = Preferences.current
    #if os(iOS)
    manager.allowsBackgroundLocationUpdates = manager.authorizationStatus == .authorizedAlways
    manager.showsBackgroundLocationIndicator = false
    #endif
    manager.startMonitoringSignificantLocationChanges()
    switch preferences.locationMode {
    case .significant:
      manager.stopUpdatingLocation()
    case .balanced:
      manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
      manager.distanceFilter = max(preferences.locationMinimumMeters, 100)
      manager.startUpdatingLocation()
    case .continuous:
      manager.desiredAccuracy = kCLLocationAccuracyBest
      manager.distanceFilter = max(preferences.locationMinimumMeters / 3, 10)
      manager.startUpdatingLocation()
    }
    if preferences.locationVisits {
      manager.startMonitoringVisits()
    } else {
      manager.stopMonitoringVisits()
    }
    refreshRegions()
  }

  func stop() {
    manager.stopUpdatingLocation()
    manager.stopMonitoringSignificantLocationChanges()
    manager.stopMonitoringVisits()
    manager.monitoredRegions.forEach(manager.stopMonitoring)
  }

  /// Saved places from the server become geofences. iOS allows twenty, so the closest twenty win.
  func refreshRegions() {
    manager.monitoredRegions.forEach(manager.stopMonitoring)
    guard Preferences.current.locationRegions else { return }
    let here = manager.location
    let places = Catalog.cached.places.sorted { first, second in
      guard let here else { return first.name < second.name }
      return here.distance(from: CLLocation(latitude: first.lat, longitude: first.lng)) < here.distance(from: CLLocation(latitude: second.lat, longitude: second.lng))
    }
    for place in places.prefix(20) {
      let region = CLCircularRegion(
        center: CLLocationCoordinate2D(latitude: place.lat, longitude: place.lng),
        radius: min(max(place.radius ?? 150, 100), manager.maximumRegionMonitoringDistance),
        identifier: "place:\(place.id):\(place.name)",
      )
      region.notifyOnEntry = true
      region.notifyOnExit = true
      manager.startMonitoring(for: region)
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    authorizationContinuation?.resume(returning: manager.authorizationStatus)
    authorizationContinuation = nil
    if Feature.location.isEnabled { start() }
  }

  /// When the newest fix sent was taken, kept across launches. iOS hands over the last fix it had
  /// each time monitoring starts, however old, and without this every launch sent it again as a move.
  private var lastSentAt: Date {
    get { SharedStore.defaults.object(forKey: SharedStore.Key.lastLocationAt) as? Date ?? .distantPast }
    set { SharedStore.defaults.set(newValue, forKey: SharedStore.Key.lastLocationAt) }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let location = locations.last, location.horizontalAccuracy >= 0, location.horizontalAccuracy < 1000 else { return }
    guard location.timestamp > lastSentAt else { return }
    if let lastSent, location.distance(from: lastSent) < Preferences.current.locationMinimumMeters,
       location.timestamp.timeIntervalSince(lastSent.timestamp) < 15 * 60 {
      return
    }
    lastSent = location
    lastSentAt = location.timestamp
    send(kind: "move", location: location, at: location.timestamp)
  }

  func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
    let departed = visit.departureDate != .distantFuture
    let location = CLLocation(latitude: visit.coordinate.latitude, longitude: visit.coordinate.longitude)
    var extra: [String: JSONValue] = ["action": .string(departed ? "departed" : "arrived")]
    if visit.arrivalDate != .distantPast { extra["arrived_at"] = .string(ISO8601.string(visit.arrivalDate)) }
    if departed { extra["departed_at"] = .string(ISO8601.string(visit.departureDate)) }
    send(kind: "visit", location: location, at: departed ? visit.departureDate : visit.arrivalDate, extra: extra, accuracy: visit.horizontalAccuracy)
  }

  func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
    regionEvent(region, action: "arrived")
  }

  func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
    regionEvent(region, action: "departed")
  }

  private func regionEvent(_ region: CLRegion, action: String) {
    guard let circle = region as? CLCircularRegion else { return }
    let parts = region.identifier.split(separator: ":", maxSplits: 2).map(String.init)
    let location = CLLocation(latitude: circle.center.latitude, longitude: circle.center.longitude)
    send(kind: "region", location: manager.location ?? location, at: Date(), extra: [
      "action": .string(action),
      "place": .string(parts.count > 2 ? parts[2] : region.identifier),
      "place_id": .string(parts.count > 1 ? parts[1] : ""),
    ])
  }

  private func send(kind: String, location: CLLocation, at date: Date, extra: [String: JSONValue] = [:], accuracy: Double? = nil) {
    var data: [String: JSONValue] = [
      "kind": .string(kind),
      "lat": .number(location.coordinate.latitude),
      "lng": .number(location.coordinate.longitude),
      "accuracy": .number(accuracy ?? location.horizontalAccuracy),
      "altitude": .number(location.altitude),
      "speed": .number(max(location.speed, 0)),
      "course": .number(location.course),
      "at": .string(ISO8601.string(date)),
    ]
    extra.forEach { data[$0.key] = $0.value }
    var item = OutboxItem(kind: .invoke, key: "ios_location", data: .object(data), source: "location")
    item.pressedAt = date
    Outbox.enqueue(item)
    Task { await Outbox.flush() }
  }
}
