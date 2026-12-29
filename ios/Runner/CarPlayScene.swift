import CarPlay
import Flutter
import MapKit
import MapboxMaps

/// Either scene may connect first. Keep no route or location in the channel
/// when the car disconnects, and request a fresh snapshot on every connection.
@MainActor
final class CarPlayLink {
  static let shared = CarPlayLink()
  private var channel: FlutterMethodChannel?
  private var ready = false
  private weak var scene: CarPlayScene?

  func register(_ messenger: FlutterBinaryMessenger) {
    ready = false
    let channel = FlutterMethodChannel(
      name: "ph.evyahe/carplay_navigation", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "ready":
        self.ready = true
        self.subscribe()
      case "update":
        if let data = call.arguments as? [String: Any] { self.scene?.render(data) }
      case "reset":
        self.ready = false
        self.scene?.render(["phase": "idle"])
      default:
        return result(FlutterMethodNotImplemented)
      }
      result(nil)
    }
  }

  func connect(_ scene: CarPlayScene) {
    self.scene = scene
    subscribe()
  }

  private func subscribe() {
    guard ready, let scene else { return }
    scene.phoneReady()
    channel?.invokeMethod("connected", arguments: true)
  }

  func disconnect(_ scene: CarPlayScene) {
    guard self.scene === scene else { return }
    self.scene = nil
    if ready { channel?.invokeMethod("connected", arguments: false) }
  }

  func action(_ method: String, revision: Int) {
    channel?.invokeMethod(method, arguments: revision)
  }
}

private typealias Coordinate = CLLocationCoordinate2D

private func coordinate(_ pair: [Double]) -> Coordinate? {
  guard pair.count == 2 else { return nil }
  let value = Coordinate(latitude: pair[0], longitude: pair[1])
  return CLLocationCoordinate2DIsValid(value) ? value : nil
}

/// This view draws only the map. CarPlay owns every control and guidance card.
final class CarPlayMap: UIViewController {
  private var map: MapView?
  private var line: PolylineAnnotationManager?
  private var markers: CircleAnnotationManager?
  private var path: [Coordinate] = []
  private var stops: [Coordinate] = []
  private var position: Coordinate?
  private(set) var overview = false
  private var zoom = 6.0
  private var lastViewport = CGRect.null
  private var base: MKMapView?
  private let cyan = UIColor(red: 0, green: 0.71, blue: 0.85, alpha: 1)
  private let teal = UIColor(red: 0, green: 0.90, blue: 0.60, alpha: 1)

  override func loadView() {
    // A car can launch before the phone initializes the Mapbox token.
    let base = MKMapView()
    base.isUserInteractionEnabled = false
    base.showsCompass = false
    base.pointOfInterestFilter = .excludingAll
    view = UIView()
    base.frame = view.bounds
    base.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(base)
    self.base = base
  }

  func enableMapbox() {
    guard map == nil else { return }
    let options = MapInitOptions(
      styleURI: traitCollection.userInterfaceStyle == .dark ? .dark : .streets)
    let map = MapView(frame: view.bounds, mapInitOptions: options)
    map.isUserInteractionEnabled = false
    map.ornaments.options.compass.visibility = .hidden
    map.ornaments.options.scaleBar.visibility = .hidden
    self.map = map
    map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(map)
    base?.removeFromSuperview()
    base = nil
    line = map.annotations.makePolylineAnnotationManager()
    markers = map.annotations.makeCircleAnnotationManager()
    frameMap()
  }

  func style(_ style: UIUserInterfaceStyle) {
    overrideUserInterfaceStyle = style
    map?.mapboxMap.styleURI = style == .dark ? .dark : .streets
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let viewport = view.safeAreaLayoutGuide.layoutFrame
    guard viewport != lastViewport else { return }
    lastViewport = viewport
    frameMap()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    frameMap()
  }

  fileprivate func setRoute(_ path: [Coordinate], stops: [Coordinate]) {
    self.path = path
    self.stops = stops
    overview = false
    if path.isEmpty {
      line?.annotations = []
    } else {
      var route = PolylineAnnotation(lineCoordinates: path)
      route.lineColor = StyleColor(cyan)
      route.lineWidth = 6
      line?.annotations = [route]
    }
  }

  fileprivate func locate(_ position: Coordinate?) {
    if self.position == nil && position != nil { zoom = 15 }
    if position == nil && path.isEmpty && self.position != nil { zoom = 6 }
    self.position = position
    func pin(_ point: Coordinate, _ color: UIColor, _ radius: Double) -> CircleAnnotation {
      var pin = CircleAnnotation(centerCoordinate: point)
      pin.circleColor = StyleColor(color)
      pin.circleStrokeWidth = 2
      pin.circleStrokeColor = StyleColor(.white)
      pin.circleRadius = radius
      return pin
    }
    var pins = stops.map { pin($0, teal, 6) }
    if let destination = path.last { pins.append(pin(destination, cyan, 7)) }
    if let position { pins.append(pin(position, .systemBlue, 9)) }
    markers?.annotations = pins
    // Keep an overview stable as the position marker advances. The route
    // bounds only need recalculation after a layout change or user action.
    if !overview { frameMap() }
  }

  func adjustZoom(_ change: Double) {
    overview = false
    zoom = min(19, max(5, zoom + change))
    frameMap(animated: true)
  }

  func toggleOverview() {
    overview.toggle()
    frameMap(animated: true)
  }

  private func frameMap(animated: Bool = false) {
    guard let map, view.safeAreaLayoutGuide.layoutFrame.width > 0,
      view.safeAreaLayoutGuide.layoutFrame.height > 0
    else { return }
    var camera = CameraOptions(
      center: position ?? path.first ?? Coordinate(latitude: 15.5, longitude: 121),
      padding: view.safeAreaInsets,
      zoom: zoom)
    if overview, !path.isEmpty,
      let fit = try? map.mapboxMap.camera(
        for: path + stops + [position].compactMap { $0 },
        camera: CameraOptions(padding: view.safeAreaInsets, bearing: 0, pitch: 0),
        coordinatesPadding: UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20),
        maxZoom: 16, offset: nil)
    {
      camera = fit
    }
    map.camera.cancelAnimations()
    if animated && !UIAccessibility.isReduceMotionEnabled {
      map.camera.ease(to: camera, duration: 0.2, curve: .easeInOut)
    } else {
      map.mapboxMap.setCamera(to: camera)
    }
  }
}

/// One map template, independent of the role-specific Flutter phone shell.
final class CarPlayScene: UIResponder, CPTemplateApplicationSceneDelegate, CPMapTemplateDelegate {
  let map = CarPlayMap()
  let template = CPMapTemplate()
  private var navigation: CPNavigationSession?
  private var revision: Int?
  private var cueID: Int?
  private var maneuver: CPManeuver?
  private var pause: String?
  private var voiceTitle: String?

  func templateApplicationScene(
    _ scene: CPTemplateApplicationScene,
    didConnect controller: CPInterfaceController, to window: CPWindow
  ) {
    if #available(iOS 15.4, *) { map.style(scene.contentStyle) }
    window.rootViewController = map
    template.mapDelegate = self
    template.automaticallyHidesNavigationBar = true
    template.hidesButtonsWithNavigationBar = true
    controller.setRootTemplate(template, animated: false) { [weak self] success, _ in
      guard success, let self, window.rootViewController === self.map else { return }
      CarPlayLink.shared.connect(self)
    }
  }

  func phoneReady() {
    map.enableMapbox()
    template.mapButtons = buttons(active: navigation != nil)
  }

  func contentStyleDidChange(_ contentStyle: UIUserInterfaceStyle) {
    map.style(contentStyle)
  }

  func templateApplicationScene(
    _ scene: CPTemplateApplicationScene,
    didDisconnect controller: CPInterfaceController, from window: CPWindow
  ) {
    CarPlayLink.shared.disconnect(self)
    template.mapDelegate = nil
    clear(arrived: false)
    window.rootViewController = nil
  }

  func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
    guard let revision else { return }
    CarPlayLink.shared.action("end", revision: revision)
    clear(arrived: false)
  }

  private func buttons(active: Bool) -> [CPMapButton] {
    func button(_ symbol: String, _ action: @escaping (CarPlayMap) -> Void) -> CPMapButton {
      let button = CPMapButton { [weak self] _ in
        guard let self else { return }
        action(self.map)
        if self.navigation != nil {
          self.template.mapButtons.last?.image = UIImage(
            systemName: self.map.overview ? "location.fill" : "map")
        }
      }
      button.image = UIImage(systemName: symbol)
      return button
    }
    var buttons = [button("plus") { $0.adjustZoom(1) }, button("minus") { $0.adjustZoom(-1) }]
    if active {
      buttons.append(button("map") { $0.toggleOverview() })
    }
    return buttons
  }

  private func clear(arrived: Bool) {
    revision = nil
    let old = navigation
    navigation = nil
    if arrived { old?.finishTrip() } else { old?.cancelTrip() }
    cueID = nil
    maneuver = nil
    pause = nil
    voiceTitle = nil
    template.leadingNavigationBarButtons = []
    template.trailingNavigationBarButtons = []
    template.mapButtons = buttons(active: false)
    map.setRoute([], stops: [])
  }

  private func begin(_ id: Int, _ data: [String: Any]) {
    clear(arrived: false)
    let path = (data["path"] as? [[Double]] ?? []).compactMap(coordinate)
    guard path.count > 1, let first = path.first, let last = path.last,
      let name = data["destination"] as? String
    else { return }
    let stops = (data["stops"] as? [[Double]] ?? []).compactMap(coordinate)
    map.setRoute(path, stops: stops)
    let choice = CPRouteChoice(
      summaryVariants: [name], additionalInformationVariants: [],
      selectionSummaryVariants: [name])
    let origin = MKMapItem(placemark: MKPlacemark(coordinate: first))
    let destination = MKMapItem(placemark: MKPlacemark(coordinate: last))
    destination.name = name
    let trip = CPTrip(origin: origin, destination: destination, routeChoices: [choice])
    revision = id
    navigation = template.startNavigationSession(for: trip)
    template.mapButtons = buttons(active: true)
    template.trailingNavigationBarButtons = [
      CPBarButton(title: "End route") { _ in CarPlayLink.shared.action("end", revision: id) }
    ]
  }

  func render(_ data: [String: Any]) {
    let position = (data["position"] as? [Double]).flatMap(coordinate)
    let phase = data["phase"] as? String
    guard let id = data["revision"] as? Int, phase == "live" || phase == "paused" else {
      if revision != nil { clear(arrived: phase == "arrived") }
      map.locate(position)
      return
    }
    if id != revision { begin(id, data) }
    map.locate(position)
    guard let navigation else { return }
    let title =
      data["voiceAvailable"] as? Bool == true
      ? (data["muted"] as? Bool == true ? "Unmute" : "Mute") : nil
    if title != voiceTitle {
      voiceTitle = title
      template.leadingNavigationBarButtons =
        title.map { title in
          [CPBarButton(title: title) { _ in CarPlayLink.shared.action("voice", revision: id) }]
        } ?? []
    }
    if phase == "paused" {
      let reason = data["pause"] as? String ?? "Guidance paused"
      if pause != reason {
        pause = reason
        maneuver = nil
        cueID = nil
        navigation.pauseTrip(
          for: reason == "Rerouting" ? .rerouting : .locating, description: reason)
      }
      return
    }
    pause = nil
    guard let trip = Self.estimates(data, "meters", "seconds"),
      let next = Self.estimates(data, "cueMeters", "cueSeconds"),
      let text = data["instruction"] as? String, let key = data["cueAt"] as? Int
    else { return }
    template.updateEstimates(trip, for: navigation.trip)
    if cueID != key || maneuver?.instructionVariants.first != text {
      let cue = CPManeuver()
      cue.instructionVariants = [text]
      if let symbol = Self.symbol(
        type: data["type"] as? String, modifier: data["modifier"] as? String)
      {
        cue.symbolImage = UIImage(systemName: symbol)
      }
      cue.initialTravelEstimates = next
      navigation.upcomingManeuvers = [cue]
      maneuver = cue
      cueID = key
    } else if let maneuver {
      navigation.updateEstimates(next, for: maneuver)
    }
  }

  static func estimates(_ data: [String: Any], _ distance: String, _ time: String)
    -> CPTravelEstimates?
  {
    guard let meters = data[distance] as? Double, let seconds = data[time] as? Double,
      meters.isFinite, seconds.isFinite, meters >= 0, seconds >= 0
    else { return nil }
    let distance = Measurement(value: meters, unit: UnitLength.meters)
    return CPTravelEstimates(
      distanceRemaining: meters < 1000 ? distance : distance.converted(to: .kilometers),
      timeRemaining: seconds)
  }

  static func symbol(type: String?, modifier: String?) -> String? {
    switch type {
    case "arrive": return "flag.fill"
    case "charge": return "bolt.fill"
    case "roundabout", "rotary", "roundabout turn": return "arrow.triangle.turn.up.right.circle"
    default: break
    }
    switch modifier {
    case "uturn": return "arrow.uturn.down"
    case "left", "sharp left", "slight left": return "arrow.turn.up.left"
    case "right", "sharp right", "slight right": return "arrow.turn.up.right"
    case "straight": return "arrow.up"
    default: return nil
    }
  }
}
