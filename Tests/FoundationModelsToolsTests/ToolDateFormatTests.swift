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

  @Test(
    "A day in words is counted from today",
    arguments: [
      ("today 15:00", "2026-12-24 15:00"), ("Tomorrow at 15:00", "2026-12-25 15:00"),
      ("yesterday 15:00", "2026-12-23 15:00"), ("Friday 15:00", "2026-12-25 15:00"),
      ("next Monday 15:00", "2026-12-28 15:00"), ("last Friday 15:00", "2026-12-18 15:00"),
      // Today is a Thursday, and it is 10:00.
      ("Thursday 15:00", "2026-12-24 15:00"), ("Thursday 09:00", "2026-12-31 09:00"),
      ("next Thursday 15:00", "2026-12-31 15:00"), ("last Thursday 15:00", "2026-12-17 15:00"),
      ("day after tomorrow 15:00", "2026-12-26 15:00"),
      ("day 2 15:00", "2027-01-02 15:00"), ("day 24 15:00", "2026-12-24 15:00"),
      ("January 15 15:00", "2027-01-15 15:00"),
      ("January 15, 2027 15:00", "2027-01-15 15:00"), ("1 December 2026 at 15:00", "2026-12-01 15:00"),
      ("Friday, December 25, 2026 15:00", "2026-12-25 15:00"), ("Friday 2026-12-25 15:00", "2026-12-25 15:00"),
      ("Tuesday in two weeks 09:00", "2027-01-05 09:00"), ("two weeks from now 09:00", "2027-01-07 09:00"),
      ("next week Tuesday 09:00", "2026-12-29 09:00"), ("Sunday next week 09:00", "2027-01-03 09:00"),
      ("Friday 3 PM", "2026-12-25 15:00"), ("tomorrow 12:30 a.m.", "2026-12-25 00:30"),
      ("Friday, December 25th 15:00", "2026-12-25 15:00"), ("the 2nd 09:00", "2027-01-02 09:00"),
      ("2020-01-05 15:00", "2020-01-05 15:00")
    ])
  func relativeDays(text: String, expected: String) throws {
    let format = ToolDateFormat(timeZone: TimeZone(identifier: "Asia/Kolkata")!)
    let now = try #require(format.date(from: "2026-12-24 10:00"))
    #expect(try format.date(from: text, relativeTo: now, requiresTime: true) == format.date(from: expected))
  }

  @Test("A day in words without a time is the start of that day, unless a time is required")
  func relativeDayWithoutTime() throws {
    let format = ToolDateFormat(timeZone: TimeZone(identifier: "America/New_York")!)
    let now = try #require(format.date(from: "2026-03-07 23:30"))
    #expect(try format.date(from: "Saturday", relativeTo: now) == format.date(from: "2026-03-07"))
    #expect(try format.date(from: "tomorrow", relativeTo: now) == format.date(from: "2026-03-08"))
    #expect(try format.date(from: "tomorrow", relativeTo: now, requiresTime: true) == nil)
  }

  @Test(
    "Words that name no day are refused",
    arguments: [
      "", ",", "soon 15:00", "Freitag 15:00", "next 15:00", "day 32 15:00", "Friday 25:00",
      "February 30 15:00", "February 30, 2027 15:00",
      "Monday, December 25, 2026 15:00", "next week 15:00", "Tuesday in some weeks 15:00"
    ])
  func unknownDays(text: String) throws {
    #expect(try ToolDateFormat(locale: Locale(identifier: "en_US")).date(from: text, relativeTo: .now) == nil)
  }

  @Test("A date without a year that has just passed is refused with the coming days")
  func justPassedDate() throws {
    let format = ToolDateFormat()
    let now = try #require(format.date(from: "2026-12-24 10:00"))
    let error = #expect(throws: ToolMutationOperationError.self) {
      try format.date(from: "December 2 15:00", relativeTo: now)
    }
    #expect(error?.failureDescription.contains("Today is Thursday 2026-12-24, Friday 2026-12-25") == true)
    #expect(try format.date(from: "last December 2 15:00", relativeTo: now) == format.date(from: "2026-12-02 15:00"))
  }

  @Test(
    "A past date is questioned once and accepted when it is sent again",
    arguments: ["January 15, 2021 15:00", "yesterday 15:00"])
  func pastDateIsQuestioned(text: String) async throws {
    let service = InMemoryCalendarService()
    let confirmer = ScriptedToolMutationConfirmer(.approve)
    let tool = CalendarMutationTool(service: service, confirmation: confirmer)
    let arguments = CalendarMutationTool.Arguments(
      action: "create", title: "Dentist", startDate: text)

    let first = try await tool.call(arguments: arguments)
    #expect(try first.value(String.self, forProperty: "status") == "failed")
    #expect(try first.value(String.self, forProperty: "message").contains("before today"))
    #expect(await confirmer.requests().isEmpty)

    let otherTool = CalendarMutationTool(service: service, confirmation: confirmer)
    let other = try await otherTool.call(arguments: arguments)
    #expect(try other.value(String.self, forProperty: "status") == "failed")

    let second = try await tool.call(arguments: arguments)
    #expect(try second.value(String.self, forProperty: "status") == "success")
  }

  @Test(
    "A date that cannot be read is handed back with the forms that can",
    arguments: ["next week 09:00", "in the evening", "Friday 25:00"])
  func unreadableDateIsHandedBack(text: String) async throws {
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve, .approve])
    let calendar = CalendarMutationTool(service: InMemoryCalendarService(), confirmation: confirmer)
    let reminders = RemindersMutationTool(service: InMemoryRemindersService(), confirmation: confirmer)

    let answers = [
      try await calendar.call(arguments: .init(action: "create", title: "Dentist", startDate: text)),
      try await calendar.call(
        arguments: .init(action: "create", title: "Dentist", startDate: "tomorrow 15:00", endDate: text)),
      try await reminders.call(arguments: .init(action: "create", title: "Milk", dueDate: text))
    ]
    for answer in answers {
      #expect(try answer.value(String.self, forProperty: "status") == "failed")
      #expect(try answer.value(String.self, forProperty: "message").contains("'tomorrow 15:00'"))
    }
    #expect(await confirmer.requests().isEmpty)
  }

  @Test("A past ISO date with a time zone is questioned like the others")
  func pastISODateIsQuestioned() async throws {
    let tool = RemindersMutationTool(
      service: InMemoryRemindersService(), confirmation: ScriptedToolMutationConfirmer(.approve))
    let arguments = RemindersMutationTool.Arguments(action: "create", title: "Milk", dueDate: "2021-01-15T15:00:00Z")

    #expect(try await tool.call(arguments: arguments).value(String.self, forProperty: "status") == "failed")
    #expect(try await tool.call(arguments: arguments).value(String.self, forProperty: "status") == "success")
  }

  @Test(
    "An end that is only a time is on the day of the start, or after midnight",
    arguments: [
      ("16:30", "2026-12-25 16:30"), ("14:00", "2026-12-25 14:00"), ("00:30", "2026-12-26 00:30"),
      ("00:00", "2026-12-26 00:00"),
      ("5 PM", "2026-12-25 17:00"), ("90 minutes", "2026-12-25 16:30"), ("for 2 hours", "2026-12-25 17:00"),
      ("1 hour 30 minutes", "2026-12-25 16:30"), ("1.5 h", "2026-12-25 16:30"),
      ("17h", "2026-12-25 17:00"), ("17 h", "2026-12-25 17:00"), ("17h30", "2026-12-25 17:30"),
      ("2h", "2026-12-25 17:00"), ("1h30", "2026-12-25 16:30"), ("90 min", "2026-12-25 16:30"),
      ("14h", nil), ("13 h", nil), ("14h30", nil), ("for 17h", nil),
      ("Sunday 16:00", "2026-12-27 16:00")
    ] as [(String, String?)])
  func endTime(text: String, expected: String?) throws {
    let format = ToolDateFormat()
    let now = try #require(format.date(from: "2026-12-24 10:00"))
    let start = format.date(from: "2026-12-25 15:00")
    #expect(try format.endDate(from: text, start: start, relativeTo: now) == expected.flatMap { format.date(from: $0) })
    let morning = format.date(from: "2026-12-25 09:00")
    #expect(try format.endDate(from: "00:00", start: morning, relativeTo: now) == format.date(from: "2026-12-26"))
  }

  @Test(
    "Day and month names are also read in the person's language",
    arguments: [("es_ES", "15 de enero 15:00"), ("de_DE", "15. Januar 2027 15:00"), ("de_DE", "Freitag 15:00")])
  func localNames(locale: String, text: String) throws {
    let format = ToolDateFormat(locale: Locale(identifier: locale))
    let now = try #require(format.date(from: "2027-01-10 10:00"))
    #expect(try format.date(from: text, relativeTo: now) == format.date(from: "2027-01-15 15:00"))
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
      service: InMemoryRemindersService(), confirmation: confirmer, now: { expected })
    var calendar = CalendarMutationTool(
      service: InMemoryCalendarService(), confirmation: confirmer)
    calendar.now = { expected }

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
        ToolMutationDetail(label: "Due", value: "Thursday, 2026-12-24 10:00:00")) == true)
    try #require(
      RemindersReadTool.formatReminderQueryResults([reminder.value])
        .contains("Due: 2026-12-24 10:00:00"))
    try #require(EventKitRemindersService.dateComponents(expected).year == 2026)
  }
}
#endif
