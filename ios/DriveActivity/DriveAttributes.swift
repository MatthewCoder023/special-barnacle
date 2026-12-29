import ActivityKit
import Foundation

@available(iOS 16.2, *)
struct DriveAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    let instruction: String
    let symbol: String
    let distance: String?
    let summary: String?

    static let stale = Self(
      instruction: "Open EVyahe for current guidance", symbol: "location.slash",
      distance: nil, summary: nil)
  }
}
