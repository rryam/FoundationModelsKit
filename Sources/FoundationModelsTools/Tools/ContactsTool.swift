//
//  ContactsTool.swift
//  FoundationLab
//
//  Created by Rudrank Riyam on 6/17/25.
//

@preconcurrency import Contacts
import Foundation
import FoundationModels
import FoundationModelsKit

/// A tool for managing contacts using the Contacts framework.
///
/// Use `ContactsTool` to search, read, and create contacts.
/// It integrates with the system Contacts app and requires appropriate permissions.
/// Creating a contact requires an app-owned confirmation; without one, `create` throws
/// ``ToolMutationExecutionError`` and nothing is written.
///
/// The following actions are supported:
/// - `search`: Search contacts by name, full email address, or phone number
/// - `read`: Read detailed information for a specific contact by ID, without its note, which
///   apps can only fetch with the `com.apple.developer.contacts.notes` entitlement
/// - `create`: Create a new contact with provided information
///
/// ```swift
/// let session = LanguageModelSession(tools: [ContactsTool(confirmation: confirmer)])
/// let response = try await session.respond(to: "Find John's phone number")
/// ```
///
/// - Important: Requires Contacts entitlement, `NSContactsUsageDescription` in Info.plist,
///   and user permission at runtime.
public struct ContactsTool: Tool {

    /// The name of the tool, used for identification.
    public let name = "manageContacts"
    /// A brief description of the tool's functionality.
    public let description = "Search and read contacts, or create a contact after host-app confirmation"

    /// Arguments for contact operations.
    @Generable
    public struct Arguments: RuntimeCompatibleGenerable {
        /// The action to perform: "search", "read", "create"
        @Guide(description: "The action to perform: 'search', 'read', 'create'")
        public var action: String

        /// Name, full email address, or phone number to search for (for search action)
        @Guide(description: "Name, full email address, or phone number to search for (for search action)")
        public var name: String?

        /// Contact identifier for reading
        @Guide(description: "Contact identifier for reading")
        public var contactId: String?

        /// First name for creating contact
        @Guide(description: "First name for creating contact")
        public var firstName: String?

        /// Last name for creating contact
        @Guide(description: "Last name for creating contact")
        public var lastName: String?

        /// Phone number for creating contact
        @Guide(description: "Phone number for creating contact")
        public var phoneNumber: String?

        /// Email address for creating contact
        @Guide(description: "Email address for creating contact")
        public var email: String?

        /// Organization for creating contact
        @Guide(description: "Organization for creating contact")
        public var organization: String?

        public init(
            action: String = "",
            name: String? = nil,
            contactId: String? = nil,
            firstName: String? = nil,
            lastName: String? = nil,
            phoneNumber: String? = nil,
            email: String? = nil,
            organization: String? = nil
        ) {
            self.action = action
            self.name = name
            self.contactId = contactId
            self.firstName = firstName
            self.lastName = lastName
            self.phoneNumber = phoneNumber
            self.email = email
            self.organization = organization
        }
    }

    private let store = CNContactStore()
    private let executor: ToolMutationExecutor?
    private let isAccessRefused: @Sendable () -> Bool

    /// Creates a contacts tool that can search and read; `create` fails closed.
    public init() {
        self.executor = nil
        self.isAccessRefused = Self.isAccessRefused
    }

    /// Creates a contacts tool whose `create` action runs only after `confirmation` approves it.
    public init(confirmation: any ToolMutationConfirming) {
        self.init(confirmation: confirmation, isAccessRefused: Self.isAccessRefused)
    }

    init(confirmation: any ToolMutationConfirming, isAccessRefused: @escaping @Sendable () -> Bool) {
        self.executor = ToolMutationExecutor(confirmer: confirmation)
        self.isAccessRefused = isAccessRefused
    }

    @Sendable private static func isAccessRefused() -> Bool {
        [.denied, .restricted].contains(CNContactStore.authorizationStatus(for: .contacts))
    }

    public func call(arguments: Arguments) async throws -> GeneratedContent {
        let action = arguments.action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if action == "create" {
            return try await confirmAndCreate(ContactDraft(arguments))
        }

        let authorized = await requestAccess()
        guard authorized else {
            return createErrorOutput(error: ContactsError.accessDenied)
        }

        switch action {
        case "search":
            return try searchContacts(query: arguments.name)
        case "read":
            return try readContact(contactId: arguments.contactId)
        default:
            return createErrorOutput(error: ContactsError.invalidAction)
        }
    }

    private func confirmAndCreate(_ draft: ContactDraft) async throws -> GeneratedContent {
        guard !draft.firstName.isEmpty else {
            return createErrorOutput(error: ContactsError.missingName)
        }

        let request = ToolMutationRequest(
            toolName: name,
            action: "create",
            summary: "Create contact '\(draft.fullName)'",
            details: draft.details
        )
        guard let executor else {
            throw ToolMutationExecutionError.confirmationRequired(for: request)
        }
        guard !isAccessRefused() else {
            throw executor.failure(
                request: request,
                message: ContactsError.accessDenied.localizedDescription,
                commitState: .notAttempted
            )
        }

        return try await executor.execute(
            request,
            resourceID: { content in try? content.value(String.self, forProperty: "contactId") },
            operation: {
                guard await requestAccess() else {
                    throw ToolMutationOperationError(
                        failureDescription: ContactsError.accessDenied.localizedDescription,
                        commitState: .notAttempted
                    )
                }
                return try createContact(draft)
            }
        )
        .value
    }

    private func requestAccess() async -> Bool {
        do {
            return try await store.requestAccess(for: .contacts)
        } catch {
            return false
        }
    }

    private func searchContacts(query: String?) throws -> GeneratedContent {
        guard let searchQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines),
            !searchQuery.isEmpty
        else {
            return createErrorOutput(error: ContactsError.missingQuery)
        }

        let keysToFetch: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactIdentifierKey as CNKeyDescriptor
        ]

        do {
            var results: [ContactSearchResult] = []
            for lookup in ContactLookup.lookups(for: searchQuery) where results.isEmpty {
                results = try store.unifiedContacts(matching: lookup.predicate, keysToFetch: keysToFetch)
                    .map { ContactSearchResult(contact: $0, matching: lookup) }
            }

            return formatContactsOutput(contacts: results, query: searchQuery)
        } catch {
            return createErrorOutput(error: error)
        }
    }

    private func readContact(contactId: String?) throws -> GeneratedContent {
        guard let id = contactId else {
            return createErrorOutput(error: ContactsError.missingContactId)
        }

        let keysToFetch: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPostalAddressesKey as CNKeyDescriptor,
            CNContactBirthdayKey as CNKeyDescriptor
        ]

        do {
            let contact = try store.unifiedContact(withIdentifier: id, keysToFetch: keysToFetch)

            var addresses: [String] = []
            for address in contact.postalAddresses {
                let value = address.value
                let formatted = "\(value.street), \(value.city), \(value.state) \(value.postalCode)"
                addresses.append(formatted)
            }

            return GeneratedContent(properties: [
                "status": "success",
                "contactId": contact.identifier,
                "givenName": contact.givenName,
                "familyName": contact.familyName,
                "fullName": "\(contact.givenName) \(contact.familyName)".trimmingCharacters(
                    in: .whitespaces),
                "organization": contact.organizationName,
                "emails": contact.emailAddresses.map { $0.value as String },
                "phoneNumbers": contact.phoneNumbers.map { $0.value.stringValue },
                "addresses": addresses,
                "birthday": contact.birthday.flatMap(Self.birthdayText) ?? ""
            ])
        } catch {
            return createErrorOutput(error: error)
        }
    }

    private func createContact(_ draft: ContactDraft) throws -> GeneratedContent {
        let newContact = CNMutableContact()
        newContact.givenName = draft.firstName

        if let lastName = draft.lastName {
            newContact.familyName = lastName
        }

        if let email = draft.email {
            newContact.emailAddresses = [
                CNLabeledValue(label: CNLabelHome, value: NSString(string: email))
            ]
        }

        if let phone = draft.phoneNumber {
            newContact.phoneNumbers = [
                CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: phone))
            ]
        }

        if let org = draft.organization {
            newContact.organizationName = org
        }

        let saveRequest = CNSaveRequest()
        saveRequest.add(newContact, toContainerWithIdentifier: nil)

        do {
            try store.execute(saveRequest)
        } catch {
            throw ToolMutationOperationError(
                failureDescription: error.localizedDescription,
                commitState: .notCommitted
            )
        }

        return GeneratedContent(properties: [
            "status": "success",
            "message": "Contact created successfully",
            "contactId": newContact.identifier,
            "givenName": newContact.givenName,
            "familyName": newContact.familyName,
            "fullName": "\(newContact.givenName) \(newContact.familyName)".trimmingCharacters(
                in: .whitespaces),
            "email": draft.email ?? "",
            "phoneNumber": draft.phoneNumber ?? "",
            "organization": draft.organization ?? ""
        ])
    }

    private func formatContactsOutput(contacts: [ContactSearchResult], query: String) -> GeneratedContent {
        var contactsDescription = Self.formatContactSearchResults(contacts)

        if contactsDescription.isEmpty {
            contactsDescription = "No contacts found matching '\(query)'"
        }

        return GeneratedContent(properties: [
            "status": "success",
            "query": query,
            "count": contacts.count,
            "contactIds": contacts.map(\.id),
            "results": contactsDescription.trimmingCharacters(in: .whitespacesAndNewlines),
            "message": "Found \(contacts.count) contact(s) matching '\(query)'"
        ])
    }

    private func createErrorOutput(error: Error) -> GeneratedContent {
        GeneratedContent(properties: [
            "status": "error",
            "error": error.localizedDescription,
            "message": "Failed to perform contact operation"
        ])
    }
}

struct ContactDraft: Sendable {
    let firstName: String
    let lastName: String?
    let phoneNumber: String?
    let email: String?
    let organization: String?

    init(_ arguments: ContactsTool.Arguments) {
        self.firstName = arguments.firstName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.lastName = arguments.lastName
        self.phoneNumber = arguments.phoneNumber
        self.email = arguments.email
        self.organization = arguments.organization
    }

    var fullName: String {
        [firstName, lastName ?? ""].joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    var details: [ToolMutationDetail] {
        [
            ("First Name", firstName),
            ("Last Name", lastName),
            ("Phone", phoneNumber),
            ("Email", email),
            ("Organization", organization)
        ].compactMap { label, value in
            guard let value, !value.isEmpty else { return nil }
            return ToolMutationDetail(label: label, value: value)
        }
    }
}

enum ContactLookup: Equatable {
    case name(String)
    case email(String)
    case phone(String)

    /// The lookups to try in order, until one finds a contact.
    static func lookups(for query: String) -> [ContactLookup] {
        if query.contains("@") {
            return [.email(query)]
        }
        return phoneNumber(in: query).map { [.phone($0), .name(query)] } ?? [.name(query)]
    }

    /// The phone number in `text` without a `tel:` scheme or an extension, or `nil` if it is not one.
    static func phoneNumber(in text: String) -> String? {
        let number = text.lowercased()
            .replacing(/^\s*tel:/, with: "")
            .replacing(/\s*(?:;ext=\d+|[,;][\d,;#*\s]*|(?:extension|ext\.?|x|#)\s*\d+)\s*$/, with: "")
            .trimmingCharacters(in: .whitespaces)
        let isPhoneNumber = number.filter(\.isNumber).count >= 3
            && number.allSatisfy { $0.isNumber || $0.isWhitespace || "+-()./".contains($0) }
        return isPhoneNumber ? number : nil
    }

    /// The value the lookup matched, or the first one when it matched something else.
    func preferredEmail(from emails: [String]) -> String? {
        guard case .email(let wanted) = self else { return emails.first }
        return emails.first { $0.caseInsensitiveCompare(wanted) == .orderedSame } ?? emails.first
    }

    func preferredPhone(from phones: [String]) -> String? {
        guard case .phone(let wanted) = self else { return phones.first }
        return phones.first { Self.isSamePhone($0, wanted) } ?? phones.first
    }

    /// Compares digits, allowing one number to leave out its country code or have a trunk zero.
    private static func isSamePhone(_ lhs: String, _ rhs: String) -> Bool {
        let numbers = [lhs, rhs]
            .map { String((phoneNumber(in: $0) ?? $0).filter(\.isNumber).drop { $0 == "0" }) }
            .sorted { $0.count < $1.count }
        return numbers[0] == numbers[1] || (numbers[0].count >= 7 && numbers[1].hasSuffix(numbers[0]))
    }

    var predicate: NSPredicate {
        switch self {
        case .name(let name):
            CNContact.predicateForContacts(matchingName: name)
        case .email(let email):
            CNContact.predicateForContacts(matchingEmailAddress: email)
        case .phone(let phone):
            CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone))
        }
    }
}

struct ContactSearchResult: Sendable {
    let id: String
    let givenName: String
    let familyName: String
    let email: String?
    let phone: String?
    let organization: String?

    init(
        id: String,
        givenName: String,
        familyName: String,
        email: String? = nil,
        phone: String? = nil,
        organization: String? = nil
    ) {
        self.id = id
        self.givenName = givenName
        self.familyName = familyName
        self.email = email
        self.phone = phone
        self.organization = organization
    }

    init(contact: CNContact, matching lookup: ContactLookup) {
        self.id = contact.identifier
        self.givenName = contact.givenName
        self.familyName = contact.familyName
        self.email = lookup.preferredEmail(from: contact.emailAddresses.map { $0.value as String })
        self.phone = lookup.preferredPhone(from: contact.phoneNumbers.map(\.value.stringValue))
        self.organization = contact.organizationName.isEmpty ? nil : contact.organizationName
    }
}

extension ContactsTool {
    /// `YYYY-MM-DD`, or `MM-DD` for a birthday without a year.
    static func birthdayText(_ birthday: DateComponents) -> String? {
        guard let month = birthday.month, let day = birthday.day else { return nil }
        let monthAndDay = String(format: "%02d-%02d", month, day)
        return birthday.year.map { String(format: "%04d-", $0) + monthAndDay } ?? monthAndDay
    }

    static func formatContactSearchResults(_ contacts: [ContactSearchResult]) -> String {
        var contactsDescription = ""

        for (index, contact) in contacts.enumerated() {
            let name = "\(contact.givenName) \(contact.familyName)"
                .trimmingCharacters(in: .whitespaces)
            let email = contact.email ?? "No email"
            let phone = contact.phone ?? "No phone"
            let org = contact.organization.map { " (\($0))" } ?? ""

            contactsDescription +=
                "\(index + 1). \(name)\(org) - Contact ID: \(contact.id), Email: \(email), Phone: \(phone)\n"
        }

        return contactsDescription
    }
}

enum ContactsError: Error, LocalizedError {
    case accessDenied
    case invalidAction
    case missingQuery
    case missingContactId
    case missingName

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Access to contacts denied. Please grant permission in Settings."
        case .invalidAction:
            return "Invalid action. Use 'search', 'read', or 'create'."
        case .missingQuery:
            return "Search query is required."
        case .missingContactId:
            return "Contact ID is required."
        case .missingName:
            return "Given name is required to create a contact."
        }
    }
}
