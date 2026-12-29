import ActivityKit
import Flutter
import UIKit

/// The location stream and speech do not depend on Live Activity availability.
@MainActor
enum DriveDisplay {
  static func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "ph.evyahe/background_navigation", binaryMessenger: messenger)
    if #available(iOS 16.2, *) {
      let display = DriveActivityController()
      display.clearPreviousDrives()
      channel.setMethodCallHandler { call, result in
        switch call.method {
        case "start", "update":
          if let values = call.arguments as? [String: String] {
            display.show(values, start: call.method == "start")
          }
          result(true)
        case "stop":
          display.end()
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    } else {
      // Earlier iPhones still support spoken guidance while locked.
      channel.setMethodCallHandler { _, result in result(true) }
    }
  }
}

@available(iOS 16.2, *)
@MainActor
final class DriveActivityController {
  private var current: Activity<DriveAttributes>?

  func clearPreviousDrives() {
    // A killed process has no route to restore. Never revive its last turn.
    for activity in Activity<DriveAttributes>.activities {
      Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
  }

  static func content(_ values: [String: String]) -> ActivityContent<DriveAttributes.ContentState>? {
    guard let instruction = values["instruction"], !instruction.isEmpty else { return nil }
    let symbol = CarPlayScene.symbol(type: values["type"], modifier: values["modifier"])
      ?? (values["distance"] == nil ? "location.slash" : "location.fill")
    let state = DriveAttributes.ContentState(
      instruction: instruction, symbol: symbol, distance: values["distance"],
      summary: values["summary"])
    return ActivityContent(state: state, staleDate: Date().addingTimeInterval(30))
  }

  func show(_ values: [String: String], start: Bool) {
    guard let content = Self.content(values) else { return }
    if start {
      end()
      guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
      current = try? Activity.request(attributes: DriveAttributes(), content: content)
    } else if let activity = current {
      Task { await activity.update(content) }
    }
  }

  func end() {
    guard let activity = current else { return }
    current = nil
    Task { await activity.end(nil, dismissalPolicy: .immediate) }
  }
}
