import Flutter
import Foundation
import UIKit

#if canImport(AlarmKit)
import AlarmKit
import AppIntents
import SwiftUI

@available(iOS 26.0, *)
nonisolated struct KetionAlarmMetadata: AlarmMetadata {
  var reminderId: String
  var title: String
  var occurrenceIso: String
}

@available(iOS 26.0, *)
enum KetionAlarmActionStore {
  private static let actionsKey = "ketion.alarmkit.pending_actions"
  private static let scheduledKey = "ketion.alarmkit.scheduled_ids"
  private static let lock = NSLock()
  private static var suppressedIds: Set<String> = []

  static func append(action: String, reminderId: String, occurrenceIso: String) {
    let normalizedId = reminderId.lowercased()
    lock.lock()
    var list = UserDefaults.standard.array(forKey: actionsKey) as? [[String: String]] ?? []
    list.append([
      "action": action,
      "id": normalizedId,
      "occurrenceTime": occurrenceIso,
    ])
    UserDefaults.standard.set(list, forKey: actionsKey)
    lock.unlock()

    AlarmKitBridge.emitLiveActionAvailable()
  }

  static func drain() -> [[String: String]] {
    lock.lock()
    defer { lock.unlock() }
    let list = UserDefaults.standard.array(forKey: actionsKey) as? [[String: String]] ?? []
    UserDefaults.standard.removeObject(forKey: actionsKey)
    return list
  }

  static func markScheduled(_ id: String) {
    let normalizedId = id.lowercased()
    lock.lock()
    defer { lock.unlock() }
    var ids = Set(UserDefaults.standard.stringArray(forKey: scheduledKey) ?? [])
    ids.insert(normalizedId)
    UserDefaults.standard.set(Array(ids), forKey: scheduledKey)
    suppressedIds.remove(normalizedId)
  }

  static func removeScheduled(_ id: String) {
    let normalizedId = id.lowercased()
    lock.lock()
    defer { lock.unlock() }
    var ids = Set(UserDefaults.standard.stringArray(forKey: scheduledKey) ?? [])
    ids.remove(normalizedId)
    UserDefaults.standard.set(Array(ids), forKey: scheduledKey)
  }

  static func clearScheduled() {
    lock.lock()
    defer { lock.unlock() }
    UserDefaults.standard.removeObject(forKey: scheduledKey)
  }

  static func scheduledIds() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    return UserDefaults.standard.stringArray(forKey: scheduledKey) ?? []
  }

  static func suppress(_ id: String) {
    let normalizedId = id.lowercased()
    lock.lock()
    suppressedIds.insert(normalizedId)
    lock.unlock()
    DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
      lock.lock()
      suppressedIds.remove(normalizedId)
      lock.unlock()
    }
  }

  static func isSuppressed(_ id: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return suppressedIds.contains(id.lowercased())
  }
}

@available(iOS 26.0, *)
struct KetionStopAlarmIntent: LiveActivityIntent {
  static var title: LocalizedStringResource = "Stop Alarm"

  @Parameter(title: "Alarm ID")
  var alarmId: String

  @Parameter(title: "Occurrence Time")
  var occurrenceIso: String

  init() {
    self.alarmId = ""
    self.occurrenceIso = ""
  }

  init(alarmId: String, occurrenceIso: String) {
    self.alarmId = alarmId
    self.occurrenceIso = occurrenceIso
  }

  func perform() async throws -> some IntentResult {
    let normalizedId = alarmId.lowercased()
    if let uuid = UUID(uuidString: alarmId) {
      KetionAlarmActionStore.suppress(normalizedId)
      KetionAlarmActionStore.removeScheduled(normalizedId)
      try? AlarmManager.shared.stop(id: uuid)
      try? AlarmManager.shared.cancel(id: uuid)
    }
    if !normalizedId.isEmpty {
      KetionAlarmActionStore.append(
        action: "dismiss",
        reminderId: normalizedId,
        occurrenceIso: occurrenceIso
      )
    }
    return .result()
  }
}

@available(iOS 26.0, *)
struct KetionSnoozeAlarmIntent: LiveActivityIntent {
  static var title: LocalizedStringResource = "Snooze Alarm"

  @Parameter(title: "Alarm ID")
  var alarmId: String

  @Parameter(title: "Title")
  var alarmTitle: String

  @Parameter(title: "Occurrence Time")
  var occurrenceIso: String

  init() {
    self.alarmId = ""
    self.alarmTitle = "Alarm"
    self.occurrenceIso = ""
  }

  init(alarmId: String, alarmTitle: String, occurrenceIso: String) {
    self.alarmId = alarmId
    self.alarmTitle = alarmTitle
    self.occurrenceIso = occurrenceIso
  }

  func perform() async throws -> some IntentResult {
    guard let uuid = UUID(uuidString: alarmId) else { return .result() }
    let normalizedId = alarmId.lowercased()
    KetionAlarmActionStore.suppress(normalizedId)
    try? AlarmManager.shared.stop(id: uuid)
    try? AlarmManager.shared.cancel(id: uuid)

    let snoozeDate = Date().addingTimeInterval(10 * 60)
    let iso = ISO8601DateFormatter().string(from: snoozeDate)
    try? await AlarmKitBridge.scheduleNativeAlarm(
      uuid: uuid,
      reminderId: normalizedId,
      title: alarmTitle.isEmpty ? "Alarm" : alarmTitle,
      fireDate: snoozeDate,
      recurrenceRule: nil,
      occurrenceIso: iso
    )
    KetionAlarmActionStore.append(
      action: "snooze",
      reminderId: normalizedId,
      occurrenceIso: iso
    )
    return .result()
  }
}
#endif

enum AlarmKitBridge {
  private static let channelName = "com.ketion.app/alarmkit"
  private static var channel: FlutterMethodChannel?

  #if canImport(AlarmKit)
  @available(iOS 26.0, *)
  private static var monitoringTask: Task<Void, Never>?
  @available(iOS 26.0, *)
  private static var lastKnownActiveIds: Set<String> = []
  #endif

  static func configureChannel(with controller: FlutterViewController) {
    guard channel == nil else { return }

    let methodChannel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: controller.binaryMessenger
    )
    channel = methodChannel

    #if canImport(AlarmKit)
    if #available(iOS 26.0, *) {
      startObservingAlarms()
    }
    #endif

    methodChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "isAvailable":
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
          result(true)
          return
        }
        #endif
        result(false)

      case "scheduleAlarm":
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
          guard
            let args = call.arguments as? [String: Any],
            let id = args["id"] as? String,
            let uuid = UUID(uuidString: id),
            let title = args["title"] as? String,
            let timestampMs = args["timestampMs"] as? NSNumber
          else {
            result(false)
            return
          }
          let normalizedId = id.lowercased()
          let recurrenceRule = args["recurrenceRule"] as? String
          let fireDate = Date(timeIntervalSince1970: timestampMs.doubleValue / 1000.0)
          let occurrenceIso = (args["occurrenceIso"] as? String)
            ?? ISO8601DateFormatter().string(from: fireDate)

          Task {
            do {
              let auth = try await AlarmManager.shared.requestAuthorization()
              guard auth == .authorized else {
                DispatchQueue.main.async { result(false) }
                return
              }
              KetionAlarmActionStore.suppress(normalizedId)
              try? AlarmManager.shared.cancel(id: uuid)
              try await scheduleNativeAlarm(
                uuid: uuid,
                reminderId: normalizedId,
                title: title.isEmpty ? "Alarm" : title,
                fireDate: fireDate,
                recurrenceRule: recurrenceRule,
                occurrenceIso: occurrenceIso
              )
              DispatchQueue.main.async { result(true) }
            } catch {
              NSLog("AlarmKit schedule failed: \(error.localizedDescription)")
              DispatchQueue.main.async { result(false) }
            }
          }
          return
        }
        #endif
        result(false)

      case "cancelAlarm":
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *),
           let args = call.arguments as? [String: Any],
           let id = args["id"] as? String,
           let uuid = UUID(uuidString: id) {
          let normalizedId = id.lowercased()
          KetionAlarmActionStore.suppress(normalizedId)
          KetionAlarmActionStore.removeScheduled(normalizedId)
          try? AlarmManager.shared.stop(id: uuid)
          try? AlarmManager.shared.cancel(id: uuid)
        }
        #endif
        result(nil)

      case "cancelAllAlarms":
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
          if let alarms = try? AlarmManager.shared.alarms {
            for alarm in alarms {
              KetionAlarmActionStore.suppress(alarm.id.uuidString)
              try? AlarmManager.shared.stop(id: alarm.id)
              try? AlarmManager.shared.cancel(id: alarm.id)
            }
          }
          KetionAlarmActionStore.clearScheduled()
        }
        #endif
        result(nil)

      case "consumePendingActions":
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
          result(KetionAlarmActionStore.drain())
          return
        }
        #endif
        result([[String: String]]())

      case "getAlarmSyncState":
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
          let activeIds = ((try? AlarmManager.shared.alarms) ?? [])
            .map { $0.id.uuidString.lowercased() }
          result([
            "activeIds": activeIds,
            "scheduledIds": KetionAlarmActionStore.scheduledIds(),
          ])
          return
        }
        #endif
        result(nil)

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  #if canImport(AlarmKit)
  @available(iOS 26.0, *)
  static func emitLiveActionAvailable() {
    DispatchQueue.main.async {
      channel?.invokeMethod("onPendingActionsAvailable", arguments: nil)
    }
  }

  @available(iOS 26.0, *)
  private static func startObservingAlarms() {
    guard monitoringTask == nil else { return }
    if let initial = try? AlarmManager.shared.alarms {
      lastKnownActiveIds = Set(initial.map { $0.id.uuidString.lowercased() })
    }
    monitoringTask = Task {
      for await alarms in AlarmManager.shared.alarmUpdates {
        let currentIds = Set(alarms.map { $0.id.uuidString.lowercased() })
        let removedIds = lastKnownActiveIds.subtracting(currentIds)
        lastKnownActiveIds = currentIds

        for id in removedIds where !KetionAlarmActionStore.isSuppressed(id) {
          KetionAlarmActionStore.removeScheduled(id)
          KetionAlarmActionStore.append(
            action: "dismiss",
            reminderId: id,
            occurrenceIso: ""
          )
        }
      }
    }
  }

  @available(iOS 26.0, *)
  static func scheduleNativeAlarm(
    uuid: UUID,
    reminderId: String,
    title: String,
    fireDate: Date,
    recurrenceRule: String?,
    occurrenceIso: String
  ) async throws {
    let calendar = Calendar.current
    let comps = calendar.dateComponents([.hour, .minute, .weekday], from: fireDate)
    let schedule: Alarm.Schedule

    switch recurrenceRule?.uppercased() {
    case "DAILY":
      let time = Alarm.Schedule.Relative.Time(
        hour: comps.hour ?? 0,
        minute: comps.minute ?? 0
      )
      schedule = .relative(
        .init(
          time: time,
          repeats: .weekly([
            .sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday,
          ])
        )
      )
    case "WEEKLY":
      let time = Alarm.Schedule.Relative.Time(
        hour: comps.hour ?? 0,
        minute: comps.minute ?? 0
      )
      let weekday = mapWeekday(comps.weekday ?? 1)
      schedule = .relative(.init(time: time, repeats: .weekly([weekday])))
    default:
      schedule = .fixed(fireDate)
    }

    let snoozeButton = AlarmButton(
      text: "Snooze",
      textColor: .white,
      systemImageName: "zzz"
    )
    let alertPresentation: AlarmPresentation.Alert
    if #available(iOS 26.1, *) {
      alertPresentation = AlarmPresentation.Alert(
        title: LocalizedStringResource(stringLiteral: title),
        secondaryButton: snoozeButton,
        secondaryButtonBehavior: .custom
      )
    } else {
      let stopButton = AlarmButton(
        text: "Stop",
        textColor: .white,
        systemImageName: "xmark"
      )
      alertPresentation = AlarmPresentation.Alert(
        title: LocalizedStringResource(stringLiteral: title),
        stopButton: stopButton,
        secondaryButton: snoozeButton,
        secondaryButtonBehavior: .custom
      )
    }

    let attributes = AlarmAttributes<KetionAlarmMetadata>(
      presentation: AlarmPresentation(alert: alertPresentation),
      metadata: KetionAlarmMetadata(
        reminderId: reminderId,
        title: title,
        occurrenceIso: occurrenceIso
      ),
      tintColor: .orange
    )

    let configuration = AlarmManager.AlarmConfiguration.alarm(
      schedule: schedule,
      attributes: attributes,
      stopIntent: KetionStopAlarmIntent(
        alarmId: reminderId,
        occurrenceIso: occurrenceIso
      ),
      secondaryIntent: KetionSnoozeAlarmIntent(
        alarmId: reminderId,
        alarmTitle: title,
        occurrenceIso: occurrenceIso
      ),
      sound: .named("alarm.caf")
    )

    _ = try await AlarmManager.shared.schedule(id: uuid, configuration: configuration)
    KetionAlarmActionStore.markScheduled(reminderId)
  }

  @available(iOS 26.0, *)
  private static func mapWeekday(_ calendarWeekday: Int) -> Locale.Weekday {
    switch calendarWeekday {
    case 1: return .sunday
    case 2: return .monday
    case 3: return .tuesday
    case 4: return .wednesday
    case 5: return .thursday
    case 6: return .friday
    default: return .saturday
    }
  }
  #endif
}
