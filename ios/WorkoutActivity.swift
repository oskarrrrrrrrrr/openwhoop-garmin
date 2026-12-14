// Compiled into both the app and widget. A frame describes the editable
// set, never a second workout log. Only Flutter can confirm a set.
import Foundation
import ActivityKit
import AppIntents

struct StrengthFrame: Codable, Hashable {
  let token: String
  let exercise: String
  let muscle: String
  let set: String
  let amount: String
  let amountLabel: String
  let load: String
  let unit: String
  let effort: String
  let paused: Bool
  let canLog: Bool
  let restUntilMs: Int64?
  let german: Bool

  var restEnd: Date? {
    restUntilMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
  }
}

@available(iOS 16.1, *)
struct OpenStrapWidgetAttributes: ActivityAttributes {
  public struct ContentState: Codable, Hashable {
    var lift: StrengthFrame? = nil
    var hr: Int
    var zone: Int
    // Optional because unmeasured is not zero. A profile without the anchors
    // Keytel and Banister read cannot be scored at all, and the in-app gauge
    // shows "—" for exactly that case; these used to arrive coerced to 0, so
    // the lock screen claimed a real 0.0 strain / 0 kcal instead.
    var strain: Double?
    var calories: Int?
    var maxHr: Int
    var rhr: Int
  }
  var sessionName: String
  var startedAt: Date
  var targetKcal: Int
}

// LiveActivityIntent runs in the app process. The token must still match
// the currently displayed draft in Flutter, even on a delayed double tap.
@available(iOS 17.0, *)
@MainActor enum StrengthActions {
  static var send: ((String, String) async -> Bool)?
}

@available(iOS 17.0, *)
struct EditStrengthIntent: LiveActivityIntent {
  static var title: LocalizedStringResource = "Edit set"
  static var openAppWhenRun: Bool { true }
  static var isDiscoverable: Bool { false }
  @Parameter(title: "Set") var token: String
  init() {}
  init(_ value: String) { token = value }
  @MainActor func perform() async throws -> some IntentResult {
    _ = await StrengthActions.send?("edit", token)
    return .result()
  }
}

@available(iOS 17.0, *)
struct ConfirmStrengthIntent: LiveActivityIntent {
  static var title: LocalizedStringResource = "Log set"
  static var isDiscoverable: Bool { false }
  @Parameter(title: "Set") var token: String
  init() {}
  init(_ value: String) { token = value }
  @MainActor func perform() async throws -> some IntentResult {
    guard await StrengthActions.send?("log", token) == true else {
      throw StrengthActionError.expired
    }
    return .result()
  }
}

@available(iOS 17.0, *)
private enum StrengthActionError: LocalizedError {
  case expired
  var errorDescription: String? {
    Locale.current.language.languageCode?.identifier == "de"
        ? "Öffne Edge und prüfe den aktuellen Satz."
        : "Open Edge to review the current set."
  }
}
