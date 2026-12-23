import Foundation
import FoundationModelsToolsTestSupport
import Testing

@testable import FoundationModelsTools

@Suite("Tool Date Format Tests")
struct ToolDateFormatTests {
  @Test("Times that daylight saving skips move to the next valid time")
  func skippedTimes() {
    let saoPaulo = ToolDateFormat(timeZone: TimeZone(identifier: "America/Sao_Paulo")!)
    let newYork = ToolDateFormat(timeZone: TimeZone(identifier: "America/New_York")!)

    // Sao Paulo went from 2018-11-04 00:00 -03 straight to 01:00 -02.
    let firstMoment = Date(timeIntervalSince1970: 1_541_300_400)
    #expect(saoPaulo.date(from: "2018-11-04") == firstMoment)
    #expect(saoPaulo.date(from: "2018-11-04 00:00:00") == firstMoment)
    #expect(newYork.date(from: "2026-03-08 02:30:00").map(newYork.string) == "2026-03-08 03:00:00")
  }

  @Test("Every time skipped in any time zone from 2024 to 2030 moves to the moment after the gap")
  func skippedTimesInEveryZone() throws {
    let utc = ToolDateFormat(timeZone: .gmt)
    let formatter = utc.formatter("yyyy-MM-dd HH:mm:ss")
    let start = try #require(utc.date(from: "2024-01-01"))
    let end = try #require(utc.date(from: "2031-01-01"))
    var wrong: [String] = []
    var checked = 0

    for zone in TimeZone.knownTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:)) {
      let format = ToolDateFormat(timeZone: zone)
      var transition = zone.nextDaylightSavingTimeTransition(after: start)
      while let moment = transition, moment < end {
        let offsetBefore = zone.secondsFromGMT(for: moment - 1)
        let gap = zone.secondsFromGMT(for: moment) - offsetBefore
        for skipped in gap > 0 ? [0, gap / 2, gap - 1] : [] {
          let text = formatter.string(from: moment + TimeInterval(offsetBefore + skipped))
          checked += 1
          if format.date(from: text) != moment {
            wrong.append("\(zone.identifier) \(text)")
          }
        }
        transition = zone.nextDaylightSavingTimeTransition(after: moment)
      }
    }

    #expect(checked > 1_000)
    #expect(wrong.isEmpty, "\(wrong.count) of \(checked), such as \(wrong.prefix(3))")
  }

  @Test(
    "Impossible or incomplete dates are rejected",
    arguments: ["2026-02-30", "2026-13-01", "2026-12-24 24:00", "2026-12-24 10:60", "26-12-24", "tomorrow"]
  )
  func rejectsInvalidDates(text: String) {
    #expect(ToolDateFormat().date(from: text) == nil)
  }

  @Test("Calendar events need a time")
  func requiresTime() {
    #expect(ToolDateFormat().date(from: "2026-12-24", requiresTime: true) == nil)
  }

  #if os(macOS)
  @Test("Tools read and write Gregorian dates on a Thai device")
  func thaiDevice() async {
    await #expect(processExitsWith: .success) {
      try await LocaleCheck.run(locale: "th_TH")
    }
  }

  @Test("Tools read and write Gregorian dates on a Saudi device")
  func saudiDevice() async {
    await #expect(processExitsWith: .success) {
      try await LocaleCheck.run(locale: "ar_SA@calendar=islamic-umalqura")
    }
  }

  @Test("Tools read and write Gregorian dates on a device with the Japanese calendar")
  func japaneseCalendarDevice() async {
    await #expect(processExitsWith: .success) {
      try await LocaleCheck.run(locale: "ja_JP@calendar=japanese")
    }
  }
  #endif
}

#if os(macOS)
/// Runs in a process of its own, because the current locale and time zone belong to the process.
private enum LocaleCheck {
  static func run(locale: String) async throws {
    setenv("TZ", "UTC", 1)
    UserDefaults.standard.setVolatileDomain(
      ["AppleLocale": locale], forName: UserDefaults.argumentDomain)
    try #require(Locale.current.identifier == locale)
    try #require(Calendar.current.identifier != .gregorian)

    // 2026-12-24 10:00:00 UTC
    let expected = Date(timeIntervalSince1970: 1_798_106_400)
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve, .approve])
    let reminders = RemindersMutationTool(
      service: InMemoryRemindersService(), confirmation: confirmer)
    let calendar = CalendarMutationTool(
      service: InMemoryCalendarService(), confirmation: confirmer)

    let reminder = try await reminders.execute(
      arguments: .init(action: "create", title: "Call", dueDate: "2026-12-24 10:00:00"))
    let dayOnly = try await reminders.execute(
      arguments: .init(action: "create", title: "Call", dueDate: "12/24/2026"))
    let event = try await calendar.execute(
      arguments: .init(action: "create", title: "Call", startDate: "2026-12-24 10:00:00"))

    try #require(reminder.value.dueDate == expected)
    try #require(dayOnly.value.dueDate == expected - 36_000)
    try #require(event.value.startDate == expected)
    try #require(
      await confirmer.requests().first?.details.contains(
        ToolMutationDetail(label: "Due", value: "2026-12-24 10:00:00")) == true)
    try #require(
      RemindersReadTool.formatReminderQueryResults([reminder.value])
        .contains("Due: 2026-12-24 10:00:00"))
    try #require(EventKitRemindersService.dateComponents(expected).year == 2026)
  }
}
#endif
