//
//  LiveActivityBridge.swift
//  Runner — drives the workout Live Activity from Flutter over a MethodChannel.
//  Channel "openstrap/live_activity": start / update / end. Add to the Runner
//  target. Requires NSSupportsLiveActivities=YES in Info.plist + iOS 16.2+.
//

import Foundation
import Flutter
import UIKit
import ActivityKit

enum LiveActivityBridge {
  private static let channelName = "openstrap/live_activity"

  @MainActor static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    if #available(iOS 17, *) {
      StrengthActions.send = { action, token in
        await withCheckedContinuation { reply in
          channel.invokeMethod("strengthAction", arguments: ["action": action, "token": token]) {
            reply.resume(returning: ($0 as? Bool) == true)
          }
        }
      }
    }
    channel.setMethodCallHandler { call, result in
      guard #available(iOS 16.2, *) else { result(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "settings":
        if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url)
        }
        result(nil)
      case "start":  gen += 1; enqueue { let ok = await start(args); result(ok) }
      case "strength":
        let g = gen
        enqueue {
          guard g == gen else { result(nil); return }
          guard let data = try? JSONSerialization.data(withJSONObject: args),
                let lift = try? JSONDecoder().decode(StrengthFrame.self, from: data)
          else { result(false); return }
          let activities = Activity<OpenStrapWidgetAttributes>.activities
          for activity in activities {
            var next = activity.content.state
            next.lift = lift
            // A change to the set does not refresh the pulse sample.
            await activity.update(.init(state: next, staleDate: activity.content.staleDate))
          }
          result(!activities.isEmpty)
        }
      case "end":    gen += 1; enqueue { await end();        result(nil) }
      case "update":
        // Drop updates that a later update, start or end has overtaken, so a
        // backlog never sits ahead of end() or leaks into the next session.
        let g = gen
        latestUpdate += 1
        let n = latestUpdate
        enqueue {
          if g == gen && n == latestUpdate { await update(args) }
          result(nil)
        }
      default:       result(FlutterMethodNotImplemented)
      }
    }
  }

  // start/update/end run strictly in arrival order. As independent Tasks an
  // end() could land while start() was still awaiting a straggler's end, find
  // nothing to end, and then start() created an activity nobody ever ended.
  // The channel handler is always called on the main thread, so `tail` is only
  // touched there.
  private static var tail: Task<Void, Never>?
  private static var gen = 0
  private static var latestUpdate = 0

  private static func enqueue(_ work: @escaping () async -> Void) {
    let prev = tail
    tail = Task {
      await prev?.value
      await work()
    }
  }

  private static func i(_ a: [String: Any], _ k: String, _ d: Int = 0) -> Int {
    (a[k] as? NSNumber)?.intValue ?? d
  }
  private static func dbl(_ a: [String: Any], _ k: String, _ d: Double = 0) -> Double {
    (a[k] as? NSNumber)?.doubleValue ?? d
  }
  // Absent-preserving reads. Dart sends null for a figure it refuses to
  // fabricate; substituting a default here would put the fabrication back.
  private static func iOpt(_ a: [String: Any], _ k: String) -> Int? {
    (a[k] as? NSNumber)?.intValue
  }
  private static func dblOpt(_ a: [String: Any], _ k: String) -> Double? {
    (a[k] as? NSNumber)?.doubleValue
  }

  @available(iOS 16.2, *)
  private static func state(_ a: [String: Any]) -> OpenStrapWidgetAttributes.ContentState {
    .init(hr: i(a, "hr"), zone: i(a, "zone"), strain: dblOpt(a, "strain"),
          calories: iOpt(a, "calories"), maxHr: i(a, "maxHr", 190), rhr: i(a, "rhr", 60))
  }

  // How long a frame counts as live. The app pushes about every 4 s while the
  // band reports HR and stops pushing when it doesn't (link drop, strap off,
  // app killed), so without a stale date the lock screen kept drawing the last
  // bpm as a live reading for the life of the activity. The widget blanks HR
  // and zone once ActivityKit marks the frame stale.
  private static let liveWindow: TimeInterval = 60

  @available(iOS 16.2, *)
  private static func start(_ a: [String: Any]) async -> Bool {
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
    // One at a time — end any stragglers first, and actually wait for them:
    // an unawaited Task here used to race Activity.request below, sometimes
    // leaving a stale activity alongside the new one.
    for act in Activity<OpenStrapWidgetAttributes>.activities {
      await act.end(nil, dismissalPolicy: .immediate)
    }
    let attrs = OpenStrapWidgetAttributes(
      sessionName: a["name"] as? String ?? "Live session",
      startedAt: Date(timeIntervalSince1970: dbl(a, "startedAtMs") / 1000.0),
      targetKcal: i(a, "targetKcal", 300))
    do {
      _ = try Activity.request(
        attributes: attrs,
        content: .init(state: state(a), staleDate: Date().addingTimeInterval(liveWindow)))
      return true
    } catch {
      NSLog("LiveActivity start failed: \(error)")
      return false
    }
  }

  @available(iOS 16.2, *)
  private static func update(_ a: [String: Any]) async {
    for act in Activity<OpenStrapWidgetAttributes>.activities {
      // The strength panel has its own update cadence and no live HR.
      guard act.content.state.lift == nil else { continue }
      await act.update(.init(state: state(a), staleDate: Date().addingTimeInterval(liveWindow)))
    }
  }

  @available(iOS 16.2, *)
  private static func end() async {
    for act in Activity<OpenStrapWidgetAttributes>.activities {
      await act.end(nil, dismissalPolicy: .immediate)
    }
  }
}
