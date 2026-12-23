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

  @Test(
    "A phone number is found without its scheme, extension, or pauses",
    arguments: [
      "tel:+1-555-010-0100", "+1-555-010-0100 ext. 12", "+1-555-010-0100x12",
      "+1-555-010-0100,,12#", "+1-555-010-0100;ext=12", "+1-555-010-0100 extension 12"
    ])
  func decoratedPhoneLookup(query: String) {
    #expect(ContactLookup.lookups(for: query) == [.phone("+1-555-010-0100"), .name(query)])
  }

  @Test("Slashes may separate the parts of a phone number")
  func slashedPhoneLookup() {
    #expect(ContactLookup.phoneNumber(in: "030/123456") == "030/123456")
  }

  @Test(
    "Anything else is a name",
    arguments: ["Avery Stone", "7-Eleven", "24/7 Plumbing 555", "Smith, 555 0100", "555 0100, Smith"]
  )
  func nameLookup(query: String) {
    #expect(ContactLookup.lookups(for: query) == [.name(query)])
  }

  @Test("Results show the email address or phone number that matched")
  func showsMatchedValue() {
    let emails = ["home@a.com", "Work@b.com"]
    let phones = ["+1 555 010 0199", "+44 20 7946 0000"]

    #expect(ContactLookup.email("work@b.com").preferredEmail(from: emails) == "Work@b.com")
    #expect(ContactLookup.phone("020 7946 0000").preferredPhone(from: phones) == "+44 20 7946 0000")
    #expect(
      ContactLookup.phone("+1 555 010 0100").preferredPhone(from: phones + ["(555) 010-0100 x7"])
        == "(555) 010-0100 x7")
    #expect(ContactLookup.name("Avery").preferredEmail(from: emails) == "home@a.com")
    #expect(ContactLookup.phone("911").preferredPhone(from: phones) == "+1 555 010 0199")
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
