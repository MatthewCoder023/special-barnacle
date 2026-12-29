import ActivityKit
import AVFoundation
import CarPlay
import Testing
import UIKit

@testable import Runner

@MainActor
struct RunnerTests {
  @Test func onlyTheNewestInterruptedPromptMayRequestFreshGuidance() {
    let voice = NavigationVoice()
    var old: [Bool] = []
    var latest: [String] = []
    voice.beginInterruption()
    voice.speak("Old turn") { old.append($0 as? Bool ?? false) }
    voice.beginInterruption()
    voice.speak("New turn") { latest.append($0 as? String ?? "unexpected") }
    #expect(old == [true])
    #expect(latest.isEmpty)
    voice.endInterruption(resume: true)
    voice.endInterruption(resume: true)
    voice.stop()
    #expect(latest == ["refresh"])
  }

  @Test func declinedResumeStopAndDeviceRemovalDiscardPendingSpeech() {
    for action in ["declined", "stop", "unplugged"] {
      let voice = NavigationVoice()
      var replies: [Bool] = []
      voice.beginInterruption()
      voice.speak("Turn left") { replies.append($0 as? Bool ?? false) }
      switch action {
      case "stop": voice.stop()
      case "declined": voice.endInterruption(resume: false)
      default:
        NotificationCenter.default.post(
          name: AVAudioSession.routeChangeNotification, object: AVAudioSession.sharedInstance(),
          userInfo: [AVAudioSessionRouteChangeReasonKey:
            AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
      }
      voice.endInterruption(resume: true)
      #expect(replies == [true])
    }
  }

  @Test func audioResetAllowsRetryWithoutReplayingOldSpeech() {
    let voice = NavigationVoice()
    var replies: [String] = []
    voice.beginInterruption()
    voice.speak("Turn left") { replies.append($0 as? String ?? "unexpected") }
    NotificationCenter.default.post(
      name: AVAudioSession.mediaServicesWereResetNotification, object: AVAudioSession.sharedInstance())
    voice.endInterruption(resume: true)
    #expect(replies == ["busy"])
  }

  @Test func lockedDriveUsesLocationAndSpeechOnly() throws {
    let info = try #require(Bundle.main.infoDictionary)
    let modes = try #require(info["UIBackgroundModes"] as? [String])
    #expect(Set(modes) == ["location", "audio"])
    #expect(info["NSSupportsLiveActivities"] as? Bool == true)
    #expect(info["NSLocationAlwaysAndWhenInUseUsageDescription"] == nil)
    let plugins = try #require(Bundle.main.builtInPlugInsURL)
    let widget = try #require(Bundle(url: plugins.appendingPathComponent("DriveActivity.appex")))
    let settings = try #require(widget.infoDictionary?["NSExtension"] as? [String: Any])
    #expect(settings["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension")
  }

  @Test func liveActivityDropsStaleTurnsAndClearsDistanceOnPause() throws {
    guard #available(iOS 16.2, *) else { return }
    let start = Date()
    let cue = try #require(DriveActivityController.content([
      "instruction": "Turn right", "type": "turn", "modifier": "right", "distance": "80 m",
      "summary": "1.5 km left · ETA 3:15 PM",
    ]))
    #expect(cue.state.symbol == "arrow.turn.up.right")
    #expect(cue.state.distance == "80 m")
    let expiry = try #require(cue.staleDate)
    #expect((29...31).contains(expiry.timeIntervalSince(start)))
    let pause = try #require(DriveActivityController.content(["instruction": "Locating"]))
    #expect(pause.state.summary == nil)
    #expect(pause.state.distance == nil)
    #expect(DriveAttributes.ContentState.stale.distance == nil)
    #expect(DriveActivityController.content([:]) == nil)
  }

  @Test func carPlayUsesItsOwnNavigationScene() throws {
    let manifest = try #require(
      Bundle.main.infoDictionary?["UIApplicationSceneManifest"] as? [String: Any])
    #expect(manifest["UIApplicationSupportsMultipleScenes"] as? Bool == true)
    let roles = try #require(manifest["UISceneConfigurations"] as? [String: [[String: String]]])
    let car = try #require(roles["CPTemplateApplicationSceneSessionRoleApplication"]?.first)
    let phone = try #require(roles["UIWindowSceneSessionRoleApplication"]?.first)
    #expect(car["UISceneClassName"] == "CPTemplateApplicationScene")
    #expect(car["UISceneDelegateClassName"] == NSStringFromClass(CarPlayScene.self))
    #expect(car["UISceneStoryboardFile"] == nil)
    #expect(phone["UISceneDelegateClassName"] == NSStringFromClass(SceneDelegate.self))
    #expect(phone["UISceneStoryboardFile"] == "Main")
    let scene = CarPlayScene()
    let root: CPTemplate = scene.template
    #expect(root is CPMapTemplate)
    #expect(scene.template.leadingNavigationBarButtons.isEmpty)
    #expect(scene.template.trailingNavigationBarButtons.isEmpty)
  }

  @Test func distanceUnitsAndTimeRemainConsistent() throws {
    let trip = try #require(CarPlayScene.estimates(["m": 12500.0, "s": 660.0], "m", "s"))
    #expect(trip.distanceRemaining.converted(to: .kilometers).value == 12.5)
    #expect(trip.timeRemaining == 660)
    let cue = try #require(CarPlayScene.estimates(["m": 5.0, "s": 1.0], "m", "s"))
    #expect(cue.distanceRemaining.unit == .meters)
    #expect(CarPlayScene.estimates(["m": Double.nan, "s": 2.0], "m", "s") == nil)
    #expect(CarPlayScene.estimates(["m": 100.0, "s": -1.0], "m", "s") == nil)
  }

  @Test func guidanceSymbolsRespectManeuverAndArrival() throws {
    #expect(CarPlayScene.symbol(type: "turn", modifier: nil) == nil)
    let examples = [
      ("turn", "right", "arrow.turn.up.right"),
      ("turn", "slight left", "arrow.turn.up.left"),
      ("turn", "uturn", "arrow.uturn.down"),
      ("arrive", "right", "flag.fill"),
      ("charge", "", "bolt.fill"),
      ("roundabout", "", "arrow.triangle.turn.up.right.circle"),
    ]
    for (type, modifier, expected) in examples {
      let symbol = try #require(CarPlayScene.symbol(type: type, modifier: modifier))
      #expect(symbol == expected)
      #expect(UIImage(systemName: symbol) != nil)
    }
  }
}
