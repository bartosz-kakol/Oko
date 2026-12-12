import Contacts
import Foundation
import MessageUI
import OkoKit
import OkoNameMatch
import UIKit

/// A value snapshot of one contact (only the fields Oko may use).
nonisolated struct ContactEntry: Sendable {
    struct Labeled: Sendable {
        let label: String
        let value: String
    }

    let id: String
    let given: String
    let middle: String
    let family: String
    let nickname: String
    let organization: String
    let phones: [Labeled]
    let emails: [Labeled]

    var displayName: String {
        let full = [given, middle, family].filter { !$0.isEmpty }.joined(separator: " ")
        if !full.isEmpty { return full }
        if !nickname.isEmpty { return nickname }
        return organization
    }

    var record: NameRecord {
        NameRecord(id: id, given: given, middle: middle, family: family, nickname: nickname, organization: organization, hasPhone: !phones.isEmpty)
    }
}

/// Contacts snapshot + name index, built once per session on the first contact tool call
/// and dropped at session end.
final class ContactDirectory {
    let entries: [String: ContactEntry]
    let index: NameIndex
    let matcher = NameMatcher()

    init(entries: [ContactEntry]) {
        self.entries = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        index = matcher.index(entries.map(\.record))
    }

    static func load() async throws -> ContactDirectory {
        let entries = try await Task.detached(priority: .userInitiated) { try Self.fetchEntries() }.value
        return ContactDirectory(entries: entries)
    }

    nonisolated private static func fetchEntries() throws -> [ContactEntry] {
        let keys = [
            CNContactGivenNameKey, CNContactMiddleNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
            CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey,
        ] as [CNKeyDescriptor]
        var result: [ContactEntry] = []
        try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
            result.append(ContactEntry(
                id: contact.identifier,
                given: contact.givenName, middle: contact.middleName, family: contact.familyName,
                nickname: contact.nickname, organization: contact.organizationName,
                phones: contact.phoneNumbers.map { .init(label: englishLabel($0.label), value: $0.value.stringValue) },
                emails: contact.emailAddresses.map { .init(label: englishLabel($0.label), value: $0.value as String) }
            ))
        }
        return result
    }

    /// English label names ("mobile", "home", "iPhone", or the custom label).
    nonisolated static func englishLabel(_ label: String?) -> String {
        guard let label else { return "other" }
        let known: [String: String] = [
            CNLabelPhoneNumberMobile: "mobile", CNLabelPhoneNumberiPhone: "iPhone", CNLabelPhoneNumberMain: "main",
            CNLabelHome: "home", CNLabelWork: "work", CNLabelOther: "other", CNLabelPhoneNumberPager: "pager",
            CNLabelPhoneNumberHomeFax: "home fax", CNLabelPhoneNumberWorkFax: "work fax", CNLabelSchool: "school",
            CNLabelPhoneNumberAppleWatch: "Apple Watch",
        ]
        if let name = known[label] { return name }
        if label.hasPrefix("_$!<"), label.hasSuffix(">!$_") {
            return String(label.dropFirst(4).dropLast(4)).lowercased()
        }
        return label
    }

    func entry(_ id: String) -> ContactEntry? { entries[id] }
}

/// Shared contact logic for find/call/message.
enum ContactSupport {
    static func ensureAccess(_ context: ToolContext) async -> ToolFailure? {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized, .limited:
            return nil
        case .notDetermined:
            guard await context.ensureForeground() else { return ToolFailure(.requiresForeground, "Permission must be granted with Oko on screen.") }
            let granted = (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
            return granted ? nil : ToolFailure(.permissionDenied, "Contacts access is off.")
        default:
            return ToolFailure(.permissionDenied, "Contacts access is off.")
        }
    }

    static func directory(_ context: ToolContext) async throws -> ContactDirectory {
        if let existing = context.contacts { return existing }
        let directory = try await ContactDirectory.load()
        context.contacts = directory
        return directory
    }

    static func phoneDigits(_ number: String) -> String {
        var result = ""
        for (index, character) in number.enumerated() {
            if character.isASCII, character.isNumber { result.append(character) }
            if character == "+", index == 0 || result.isEmpty { result.append(character) }
        }
        return result
    }

    /// Resolves a `contact` argument (handle or spoken name) to one entry, or an ambiguity failure.
    static func resolve(_ contact: String, directory: ContactDirectory, context: ToolContext) -> Result<ContactEntry, ToolFailure> {
        if contact.wholeMatch(of: /c\d+/) != nil {
            guard let id = context.handles.contact(contact), let entry = directory.entry(id) else {
                return .failure(ToolFailure(.notFound, "Unknown contact id."))
            }
            return .success(entry)
        }
        let ranked = directory.matcher.rank(contact, in: directory.index)
        switch directory.matcher.classify(ranked) {
        case .none:
            return .failure(ToolFailure(.notFound, "No contact matches that name."))
        case .unique(let match):
            guard let entry = directory.entry(match.id) else { return .failure(ToolFailure(.notFound)) }
            return .success(entry)
        case .ambiguous(let matches):
            let candidates: [JSONValue] = matches.prefix(5).compactMap { match in
                guard let entry = directory.entry(match.id) else { return nil }
                return .object([
                    "id": .string(context.handles.handle(forContact: entry.id)),
                    "name": .string(entry.displayName),
                    "phone_labels": .array(entry.phones.map { .string($0.label) }),
                ])
            }
            return .failure(ToolFailure(.ambiguousContact, "Several contacts match. Ask the user which one.", extra: ["candidates": .array(candidates)]))
        }
    }

    /// Picks the number to use.
    static func number(for entry: ContactEntry, label: String?) -> Result<String, ToolFailure> {
        guard !entry.phones.isEmpty else { return .failure(ToolFailure(.notFound, "The contact has no phone number.")) }
        if let label {
            if let match = entry.phones.first(where: { $0.label.caseInsensitiveCompare(label) == .orderedSame }) {
                return .success(match.value)
            }
        } else if entry.phones.count == 1 {
            return .success(entry.phones[0].value)
        } else {
            for preferred in ["iPhone", "mobile", "main"] {
                let matches = entry.phones.filter { $0.label == preferred }
                if matches.count == 1 { return .success(matches[0].value) }
            }
        }
        let candidates: [JSONValue] = entry.phones.map { .object(["label": .string($0.label), "number": .string($0.value)]) }
        return .failure(ToolFailure(.ambiguousNumber, "Several numbers. Ask the user which one.", extra: ["candidates": .array(candidates)]))
    }

    static func disclosure(forFailure failure: ToolFailure) -> Disclosure? {
        guard case .array(let candidates)? = failure.extra["candidates"] else { return nil }
        return failure.code == .ambiguousContact
            ? Disclosure(summary: String(localized: "Shared: \(candidates.count) contacts"), payloadJSON: "")
            : Disclosure(summary: String(localized: "Shared: contact name"), payloadJSON: "")
    }

    static func failure(_ call: ToolCall, _ failure: ToolFailure) -> ToolOutcome {
        var outcome = ToolOutcome.failure(call, failure)
        if var disclosure = disclosure(forFailure: failure) {
            disclosure.payloadJSON = outcome.resultJSON
            outcome.disclosure = disclosure
        }
        return outcome
    }
}

// MARK: find_contact

struct FindContactExecutor: ToolExecutor {
    struct Input: Decodable { let name: String }

    let name = ToolName.findContact

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            return (1...100).contains(input.name.count) ? nil : ToolFailure(.invalidArguments, "name must be 1–100 characters.")
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await ContactSupport.ensureAccess(context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        let directory: ContactDirectory
        do {
            directory = try await ContactSupport.directory(context)
        } catch {
            return .failure(call, ToolFailure(.internal, "Contacts could not be read."))
        }
        let ranked = directory.matcher.rank(input.name, in: directory.index, limit: 5, minScore: NameMatcher.defaultMinScore)
        let matches: [JSONValue] = ranked.compactMap { match in
            guard let entry = directory.entry(match.id) else { return nil }
            var item: [String: JSONValue] = [
                "id": .string(context.handles.handle(forContact: entry.id)),
                "name": .string(entry.displayName),
                "phones": .array(entry.phones.map { .object(["label": .string($0.label), "number": .string($0.value)]) }),
                "emails": .array(entry.emails.map { .object(["label": .string($0.label), "address": .string($0.value)]) }),
            ]
            if !entry.nickname.isEmpty { item["nickname"] = .string(entry.nickname) }
            if !entry.organization.isEmpty { item["organization"] = .string(entry.organization) }
            return .object(item)
        }
        return fitList(matches, key: "matches", call: call) { count in
            Disclosure(summary: String(localized: "Shared: \(count) contacts"), payloadJSON: "")
        }
    }
}

// MARK: start_call

struct StartCallExecutor: ToolExecutor {
    struct Input: Decodable {
        let contact: String?
        let phone_number: String?
        let phone_label: String?
    }

    let name = ToolName.startCall

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            guard (input.contact != nil) != (input.phone_number != nil) else {
                return ToolFailure(.invalidArguments, "Pass exactly one of contact or phone_number.")
            }
            if let contact = input.contact, contact.count > 100 { return ToolFailure(.invalidArguments, "contact is too long.") }
            if let number = input.phone_number, number.count > 32 || ContactSupport.phoneDigits(number).isEmpty {
                return ToolFailure(.invalidArguments, "phone_number is not valid.")
            }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        let number: String
        let displayName: String
        if let contact = input.contact {
            if let failure = await ContactSupport.ensureAccess(context) { return .failure(call, failure) }
            guard let directory = try? await ContactSupport.directory(context) else {
                return .failure(call, ToolFailure(.internal, "Contacts could not be read."))
            }
            switch ContactSupport.resolve(contact, directory: directory, context: context) {
            case .failure(let failure): return ContactSupport.failure(call, failure)
            case .success(let entry):
                switch ContactSupport.number(for: entry, label: input.phone_label) {
                case .failure(let failure): return ContactSupport.failure(call, failure)
                case .success(let value):
                    number = value
                    displayName = entry.displayName
                }
            }
        } else {
            number = input.phone_number ?? ""
            displayName = number
        }
        let digits = ContactSupport.phoneDigits(number)
        guard let url = URL(string: "tel:\(digits)"), await UIApplication.shared.open(url) else {
            return .failure(call, ToolFailure(.unavailable, "This device cannot place calls."))
        }
        var outcome = ToolOutcome.success(
            call, fields: ["name": .string(displayName)],
            confirmation: context.strings.format("tool.start_call.confirmation", displayName),
            disclosure: Disclosure(summary: String(localized: "Shared: contact name"), payloadJSON: "")
        )
        outcome.endsSession = true
        return outcome
    }
}

// MARK: compose_message

struct ComposeMessageExecutor: ToolExecutor {
    struct Input: Decodable {
        let contact: String?
        let phone_number: String?
        let body: String
    }

    let name = ToolName.composeMessage

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            guard (input.contact != nil) != (input.phone_number != nil) else {
                return ToolFailure(.invalidArguments, "Pass exactly one of contact or phone_number.")
            }
            guard (1...1000).contains(input.body.count) else { return ToolFailure(.invalidArguments, "body must be 1–1000 characters.") }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        guard MFMessageComposeViewController.canSendText() else {
            return .failure(call, ToolFailure(.unavailable, "This device cannot send text messages."))
        }
        let recipient: String
        let displayName: String
        if let contact = input.contact {
            if let failure = await ContactSupport.ensureAccess(context) { return .failure(call, failure) }
            guard let directory = try? await ContactSupport.directory(context) else {
                return .failure(call, ToolFailure(.internal, "Contacts could not be read."))
            }
            switch ContactSupport.resolve(contact, directory: directory, context: context) {
            case .failure(let failure): return ContactSupport.failure(call, failure)
            case .success(let entry):
                displayName = entry.displayName
                if entry.phones.isEmpty, let email = entry.emails.first {
                    recipient = email.value // iMessage via email
                } else {
                    switch ContactSupport.number(for: entry, label: nil) {
                    case .failure(let failure): return ContactSupport.failure(call, failure)
                    case .success(let value): recipient = value
                    }
                }
            }
        } else {
            recipient = ContactSupport.phoneDigits(input.phone_number ?? "")
            displayName = input.phone_number ?? recipient
        }
        let request = MessageComposeRequest(toolUseId: call.id, recipients: [recipient], body: input.body)
        guard context.presenter?.presentMessageCompose(request) == true else {
            return .failure(call, ToolFailure(.requiresForeground, "The message sheet could not be shown."))
        }
        var outcome = ToolOutcome.success(
            call, fields: ["name": .string(displayName)],
            confirmation: context.strings.format("tool.compose_message.confirmation", displayName),
            disclosure: Disclosure(summary: String(localized: "Shared: contact name"), payloadJSON: "")
        )
        outcome.awaitsDelivery = true
        return outcome
    }
}
