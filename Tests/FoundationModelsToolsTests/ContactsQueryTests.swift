import Foundation
import Testing

@testable import FoundationModelsTools

@Suite("Contacts Query Tests")
struct ContactsQueryTests {
  @Test("An email address is looked up as an email address")
  func emailLookup() {
    #expect(ContactLookup.lookups(for: "avery@example.com") == [.email("avery@example.com")])
  }

  @Test(
    "A phone number is looked up as a phone number first",
    arguments: ["+1 (555) 010-0100", "555.0100", "911"]
  )
  func phoneLookup(query: String) {
    #expect(ContactLookup.lookups(for: query) == [.phone(query), .name(query)])
  }

  @Test("Anything else is a name", arguments: ["Avery Stone", "7-Eleven", "24/7 Plumbing 555"])
  func nameLookup(query: String) {
    #expect(ContactLookup.lookups(for: query) == [.name(query)])
  }

  @Test("Birthdays keep their calendar day in every time zone and may lack a year")
  func birthdayText() {
    let birthday = DateComponents(
      calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "Asia/Tokyo"),
      year: 1990, month: 3, day: 9)

    #expect(ContactsTool.birthdayText(birthday) == "1990-03-09")
    #expect(ContactsTool.birthdayText(DateComponents(month: 3, day: 9)) == "03-09")
  }
}
