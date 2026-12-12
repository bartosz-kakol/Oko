import Foundation
import Testing
@testable import OkoKit

@Suite("PhraseChunker")
struct PhraseChunkerTests {
    @Test func splitsOnSentenceTerminators() {
        var chunker = PhraseChunker()
        var phrases = chunker.append("Masz jutro dwa spot")
        #expect(phrases.isEmpty)
        phrases = chunker.append("kania. Pierwsze o dziesiątej")
        #expect(phrases == ["Masz jutro dwa spotkania."])
        phrases = chunker.append("! Drugie")
        #expect(phrases == ["Pierwsze o dziesiątej!"])
        #expect(chunker.flush() == ["Drugie"])
    }

    @Test func terminatorWithoutWhitespaceDoesNotSplit() {
        var chunker = PhraseChunker()
        #expect(chunker.append("O 10.30 masz").isEmpty)
        #expect(chunker.flush() == ["O 10.30 masz"])
    }

    @Test func cutsLongBuffersAtLastSpaceOrComma() {
        var chunker = PhraseChunker()
        let long = String(repeating: "słowo ", count: 30)
        let phrases = chunker.append(long)
        #expect(!phrases.isEmpty)
        #expect(phrases.allSatisfy { $0.count <= PhraseChunker.maxPhraseLength })
        #expect(phrases.allSatisfy { !$0.hasSuffix("sło") })
    }

    @Test func stripsMarkdownAndURLs() {
        #expect(PhraseChunker.sanitize("**Hello** _there_ see https://example.com/x now `code`") == "Hello there see now code")
        #expect(PhraseChunker.sanitize("# Title  with   spaces") == "Title with spaces")
    }

    @Test func flushEmitsNothingForWhitespace() {
        var chunker = PhraseChunker()
        _ = chunker.append("   ")
        #expect(chunker.flush().isEmpty)
    }
}

@Suite("Routing")
struct RoutingTests {
    @Test func allRows() {
        #expect(Routing.route(behavior: .localConfirm, ok: true, needsModel: false, userDeclined: true) == .local)
        #expect(Routing.route(behavior: .localConfirm, ok: false, needsModel: false, userDeclined: false) == .model)
        #expect(Routing.route(behavior: .returnToModel, ok: true, needsModel: false, userDeclined: false) == .model)
        #expect(Routing.route(behavior: .conditional, ok: true, needsModel: true, userDeclined: false) == .model)
        #expect(Routing.route(behavior: .conditional, ok: true, needsModel: false, userDeclined: false) == .local)
        #expect(Routing.route(behavior: .localConfirm, ok: true, needsModel: false, userDeclined: false) == .local)
        // A declined confirmation is local even for a model-bound tool.
        #expect(Routing.route(behavior: .returnToModel, ok: false, needsModel: false, userDeclined: true) == .local)
    }

    @Test func mixedRoutesNeedModelCall() {
        #expect(!Routing.needsModelCall([.local, .local]))
        #expect(Routing.needsModelCall([.local, .model]))
        #expect(Routing.maxModelCallsPerTurn == 4)
    }
}

@Suite("Conversation")
struct ConversationTests {
    @Test func pendingResultsArePrependedBeforeText() {
        var conversation = Conversation()
        conversation.appendUserUtterance("set a timer")
        conversation.appendAssistant(ChatMessage(role: .assistant, content: [.toolUse(.init(id: "t1", name: "set_timer", input: ["duration_seconds": 300]))]))
        conversation.pendingToolResults = [ToolResultBlock(toolUseId: "t1", contentJSON: #"{"ok":true}"#, isError: false)]
        conversation.appendUserUtterance("make it ten minutes")
        let last = conversation.messages.last!
        #expect(last.role == .user)
        #expect(last.content.first?.toolResult?.toolUseId == "t1")
        #expect(last.content.last == .text("make it ten minutes"))
        #expect(conversation.pendingToolResults.isEmpty)
    }

    @Test func consecutiveUserMessagesMerge() {
        var conversation = Conversation()
        conversation.appendUserUtterance("first")
        conversation.appendUserUtterance("try again")
        #expect(conversation.messages.count == 1)
        #expect(conversation.messages[0].content == [.text("first"), .text("try again")])
    }

    @Test func undoNoteGoesAfterResultsBeforeText() {
        var conversation = Conversation()
        conversation.appendUserUtterance("a")
        conversation.appendAssistant(ChatMessage(role: .assistant, content: [.toolUse(.init(id: "t1", name: "set_timer", input: [:]))]))
        conversation.pendingToolResults = [ToolResultBlock(toolUseId: "t1", contentJSON: "{}", isError: false)]
        conversation.pendingNotes = ["[Oko note: the user tapped Undo on \"Timer set\"]"]
        conversation.appendUserUtterance("b")
        let content = conversation.messages.last!.content
        #expect(content.count == 3)
        #expect(content[0].toolResult != nil)
        #expect(content[1] == .text("[Oko note: the user tapped Undo on \"Timer set\"]"))
        #expect(content[2] == .text("b"))
    }

    @Test func newTurnRemovesEarlierThinking() {
        let thinking = ContentBlock.thinking(ThinkingBlock(thinking: "t", signature: "s"))
        let use = ToolUseBlock(id: "t1", name: "query_events", input: [:])
        var conversation = Conversation()
        conversation.appendUserUtterance("one")
        conversation.appendAssistant(ChatMessage(role: .assistant, content: [thinking, .redactedThinking(data: "d"), .toolUse(use)]))
        conversation.appendToolResults([ToolResultBlock(toolUseId: "t1", contentJSON: "{}", isError: false)])
        // Within a turn the blocks go back with the tool results.
        #expect(conversation.requestMessages()[1].content.first == thinking)

        conversation.appendAssistant(ChatMessage(role: .assistant, content: [thinking, .text("ok")]))
        conversation.appendUserUtterance("two")
        let messages = conversation.requestMessages()
        #expect(messages[1].content == [.toolUse(use)])
        #expect(messages[3].content == [.text("ok")])
    }

    @Test func thinkingOnlyMessagesAreSkipped() {
        var conversation = Conversation()
        conversation.appendUserUtterance("one")
        conversation.appendAssistant(ChatMessage(role: .assistant, content: [.thinking(ThinkingBlock(thinking: "t", signature: "s"))]))
        #expect(conversation.messages.count == 1)
    }

    @Test func trimmingWaitsForTheNextTurn() {
        var conversation = Conversation()
        for i in 0..<25 {
            conversation.appendUserUtterance("turn \(i)")
            conversation.appendAssistant(ChatMessage(role: .assistant, content: [.text("done \(i)")]))
        }
        conversation.appendUserUtterance("last")
        let first = conversation.messages.first
        conversation.appendAssistant(ChatMessage(role: .assistant, content: [.toolUse(.init(id: "t", name: "set_timer", input: [:]))]))
        conversation.appendToolResults([ToolResultBlock(toolUseId: "t", contentJSON: "{}", isError: false)])
        conversation.appendAssistant(ChatMessage(role: .assistant, content: [.text("done")]))
        #expect(conversation.messages.count > Conversation.historyLimit)
        #expect(conversation.requestMessages().first == first)
    }

    @Test func trimmingKeepsToolPairsValid() {
        var conversation = Conversation()
        for i in 0..<15 {
            conversation.appendUserUtterance("turn \(i)")
            conversation.appendAssistant(ChatMessage(role: .assistant, content: [.toolUse(.init(id: "t\(i)", name: "set_timer", input: [:]))]))
            conversation.appendToolResults([ToolResultBlock(toolUseId: "t\(i)", contentJSON: "{}", isError: false)])
            conversation.appendAssistant(ChatMessage(role: .assistant, content: [.text("done \(i)")]))
        }
        conversation.appendUserUtterance("last")
        let messages = conversation.requestMessages()
        #expect(messages.count <= Conversation.historyLimit)
        #expect(messages.first?.startsTurn == true)
        // Every tool_result refers to a tool_use that is still present.
        let uses = Set(messages.flatMap { $0.content.compactMap(\.toolUse).map(\.id) })
        let results = messages.flatMap { $0.content.compactMap(\.toolResult).map(\.toolUseId) }
        #expect(results.allSatisfy(uses.contains))
    }

    @Test func trimmingDropsOrphanedPendingResults() {
        var conversation = Conversation()
        for i in 0..<21 {
            conversation.appendUserUtterance("turn \(i)")
            conversation.appendAssistant(ChatMessage(role: .assistant, content: [.toolUse(.init(id: "t\(i)", name: "set_timer", input: [:]))]))
            conversation.pendingToolResults = [ToolResultBlock(toolUseId: "t\(i)", contentJSON: "{}", isError: false)]
        }
        conversation.appendUserUtterance("last")
        let messages = conversation.requestMessages()
        let uses = Set(messages.flatMap { $0.content.compactMap(\.toolUse).map(\.id) })
        let results = messages.flatMap { $0.content.compactMap(\.toolResult).map(\.toolUseId) }
        #expect(results.allSatisfy(uses.contains))
        #expect(messages.first?.role == .user)
    }

    @Test func updatePendingResultRewritesJSON() {
        var conversation = Conversation()
        conversation.pendingToolResults = [ToolResultBlock(toolUseId: "t1", contentJSON: #"{"ok":true}"#, isError: false)]
        let updated = conversation.updatePendingResult(toolUseId: "t1") { json in
            var object = json.objectValue ?? [:]
            object["undone_by_user"] = true
            return .object(object)
        }
        #expect(updated)
        #expect(conversation.pendingToolResults[0].contentJSON == #"{"ok":true,"undone_by_user":true}"#)
        #expect(!conversation.updatePendingResult(toolUseId: "missing") { $0 })
    }

    @Test func unansweredToolUses() {
        var conversation = Conversation()
        conversation.appendUserUtterance("x")
        conversation.appendAssistant(ChatMessage(role: .assistant, content: [
            .toolUse(.init(id: "a", name: "set_timer", input: [:])),
            .toolUse(.init(id: "b", name: "set_alarm", input: [:])),
        ]))
        conversation.pendingToolResults = [ToolResultBlock(toolUseId: "a", contentJSON: "{}", isError: false)]
        #expect(conversation.unansweredToolUseIds == ["b"])
    }
}

@Suite("Encoding")
struct EncodingTests {
    @Test func bodyUsesMessagesAPIShapes() throws {
        let body = ChatRequestBody(
            context: ChatContext(language: "pl", localTime: "2026-10-29T14:03", voice: "kasia", shortcuts: [
                ChatShortcut(handle: "s1", instruction: "Turns on the lights.", inputDescription: nil),
                ChatShortcut(handle: "s2", instruction: "Adds to the grocery list.", inputDescription: "the items"),
            ]),
            tools: [["name": "set_timer", "description": "d", "input_schema": ["type": "object"]]],
            messages: [
                ChatMessage(role: .user, content: [
                    .toolResult(ToolResultBlock(toolUseId: "t1", contentJSON: "{}", isError: true)),
                    .text("hej"),
                ]),
            ]
        )
        let json = try JSONValue.parse(String(decoding: try body.encodedBody(), as: UTF8.self))
        #expect(json["contract_version"] == 3)
        #expect(json["system"] == nil)
        #expect(json["context"] == [
            "language": "pl",
            "local_time": "2026-10-29T14:03",
            "voice": "kasia",
            "shortcuts": [
                ["handle": "s1", "instruction": "Turns on the lights."],
                ["handle": "s2", "instruction": "Adds to the grocery list.", "input_description": "the items"],
            ],
        ])
        #expect(json["tools"] == [["name": "set_timer", "description": "d", "input_schema": ["type": "object"]]])
        #expect(json["messages"] == [[
            "role": "user",
            "content": [
                ["type": "tool_result", "tool_use_id": "t1", "content": "{}", "is_error": true],
                ["type": "text", "text": "hej"],
            ],
        ]])
    }

    @Test func encodingIsDeterministic() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let body = ChatPrompt.requestBody(language: "en", now: Date(timeIntervalSince1970: 0), voicePreset: "roger", shortcuts: [], messages: [], timeZone: utc)
        #expect(try body.encodedBody() == body.encodedBody())
        let text = String(decoding: try body.encodedBody(), as: UTF8.self)
        #expect(text.hasPrefix(#"{"context":{"language":"en","local_time":"1970-01-01T00:00","shortcuts":[],"voice":"roger"},"contract_version":3,"messages":[],"tools":["#))
    }

    @Test func toolUseRoundTrip() throws {
        let block = ContentBlock.toolUse(ToolUseBlock(id: "x", name: "set_timer", input: ["duration_seconds": 60, "label": "Jajka"]))
        let data = try JSONEncoder().encode(block)
        #expect(try JSONDecoder().decode(ContentBlock.self, from: data) == block)
    }
}

@Suite("AssertionCanonical")
struct AssertionCanonicalTests {
    struct Fixture: Decodable {
        struct Case: Decodable {
            let target: String
            let body: String
            let timestamp_ms: Int64
            let canonical: String
            let client_data_hash_hex: String
        }
        let cases: [Case]
    }

    @Test func matchesSharedFixture() throws {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/assertion_canonical", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        for item in fixture.cases {
            #expect(AssertionCanonical.canonicalString(target: item.target, body: Data(item.body.utf8), timestampMs: item.timestamp_ms) == item.canonical)
            let hash = AssertionCanonical.clientDataHash(target: item.target, body: Data(item.body.utf8), timestampMs: item.timestamp_ms)
            #expect(hash.map { String(format: "%02x", $0) }.joined() == item.client_data_hash_hex)
        }
        #expect(AssertionCanonical.ttsTarget(voice: "kasia", language: "pl") == "tts?voice=kasia&language=pl")
    }
}

@Suite("ToolContract")
struct ToolContractTests {
    @Test func bundledContractListsEveryTool() {
        let contract = ToolContract.bundled
        #expect(contract.version == 3)
        #expect(contract.tools.map(\.name) == ToolName.allCases)
        #expect(contract.metadata(for: .runShortcut)?.behavior == .conditional)
        #expect(contract.metadata(for: .deleteEvent)?.requiresConfirmation == true)
        #expect(contract.metadata(for: .setTimer)?.undo == true)
        #expect(contract.tools(ofIntegration: "spotify").map(\.name) == [.spotifySearch, .spotifyLikedSongs])
        #expect(contract.metadata(for: .playMusic)?.integration == nil)
    }

    @Test func integrationToolsComeAfterTheCoreTools() {
        // Core tools are cached for everyone, so they come first and never depend on settings.
        let names = ToolContract.bundled.tools.map(\.name)
        let firstIntegrationTool = ToolContract.bundled.tools.firstIndex { $0.integration != nil }
        let lastCoreTool = ToolContract.bundled.tools.lastIndex { $0.integration == nil }
        #expect(firstIntegrationTool != nil && lastCoreTool != nil)
        if let firstIntegrationTool, let lastCoreTool { #expect(lastCoreTool < firstIntegrationTool, "\(names)") }
    }

    @Test func everyToolHasADescriptionAndObjectSchema() {
        for tool in ToolContract.bundled.tools {
            #expect(!tool.description.isEmpty, "\(tool.name.rawValue)")
            #expect(tool.inputSchema["type"] == "object", "\(tool.name.rawValue)")
            #expect(tool.inputSchema["properties"]?.objectValue != nil, "\(tool.name.rawValue)")
            // The system prompt tells the model what "[device confirms]" means.
            #expect(tool.description.hasPrefix("[device confirms]") == (tool.behavior == .localConfirm), "\(tool.name.rawValue)")
        }
    }
}

@Suite("ChatPrompt")
struct ChatPromptTests {
    let shortcuts = [
        ChatShortcut(handle: "s1", instruction: "Turns on the lights.", inputDescription: nil),
        ChatShortcut(handle: "s2", instruction: "Adds to the grocery list.", inputDescription: "the items"),
    ]

    static let integrationToolCount = ToolContract.bundled.tools.filter { $0.integration != nil }.count

    @Test func toolsWithoutShortcutsOmitRunShortcut() {
        let tools = ChatPrompt.tools(shortcuts: [])
        #expect(tools.count == ToolName.allCases.count - 1 - Self.integrationToolCount)
        #expect(!tools.contains { $0["name"] == "run_shortcut" })
        #expect(tools.last?["name"] == "current_location")
        #expect(tools.last?["cache_control"] == ["type": "ephemeral"])
        #expect(tools.dropLast().allSatisfy { $0["cache_control"] == nil })
    }

    @Test func runShortcutIsRestrictedToHandles() {
        let tools = ChatPrompt.tools(shortcuts: shortcuts)
        #expect(tools.count == ToolName.allCases.count - Self.integrationToolCount)
        let shortcutTool = tools.last
        #expect(shortcutTool?["name"] == "run_shortcut")
        #expect(shortcutTool?["cache_control"] == nil)
        #expect(shortcutTool?["input_schema"]?["properties"]?["shortcut"]?["enum"] == ["s1", "s2"])
        #expect(tools[tools.count - 2]["cache_control"] == ["type": "ephemeral"])
    }

    @Test func integrationToolsFollowTheCachedCoreTools() {
        let tools = ChatPrompt.tools(shortcuts: shortcuts, integrations: ["spotify"])
        #expect(tools.count == ToolName.allCases.count)
        #expect(tools.suffix(4).map { $0["name"] } == ["current_location", "spotify_search", "spotify_liked_songs", "run_shortcut"])
        // The breakpoint stays on the last core tool, so turning an integration on keeps the cache.
        #expect(tools.filter { $0["cache_control"] != nil }.map { $0["name"] } == ["current_location"])
        // Unknown integrations add nothing.
        #expect(ChatPrompt.tools(shortcuts: [], integrations: ["tidal"]) == ChatPrompt.tools(shortcuts: []))
    }

    @Test func musicProviderIsSentOnlyWhenSet() throws {
        let plain = ChatPrompt.requestBody(language: "en", now: .now, voicePreset: "roger", shortcuts: [], messages: [])
        let spotify = ChatPrompt.requestBody(language: "en", now: .now, voicePreset: "roger", shortcuts: [], musicProvider: "spotify", messages: [])
        let plainJSON = try JSONValue.parse(String(decoding: try plain.encodedBody(), as: UTF8.self))
        let spotifyJSON = try JSONValue.parse(String(decoding: try spotify.encodedBody(), as: UTF8.self))
        #expect(plainJSON["context"]?["music_provider"] == nil)
        #expect(spotifyJSON["context"]?["music_provider"] == "spotify")
    }

    @Test func writingStyleIsSentOnlyWhenUsed() throws {
        let marked = [
            ChatShortcut(handle: "s1", instruction: "Posts to Slack.", inputDescription: "the post", useWritingStyle: true),
            ChatShortcut(handle: "s2", instruction: "Adds to the grocery list.", inputDescription: "the items"),
        ]
        let plain = ChatPrompt.requestBody(language: "en", now: .now, voicePreset: "roger", shortcuts: shortcuts, messages: [])
        let styled = ChatPrompt.requestBody(
            language: "en", now: .now, voicePreset: "roger", shortcuts: marked, writingSamples: ["hey!! late, 10 min"], messages: []
        )
        let plainJSON = try JSONValue.parse(String(decoding: try plain.encodedBody(), as: UTF8.self))
        let styledJSON = try JSONValue.parse(String(decoding: try styled.encodedBody(), as: UTF8.self))
        #expect(plainJSON["context"]?["writing_samples"] == nil)
        #expect(plainJSON["context"]?["shortcuts"] == [
            ["handle": "s1", "instruction": "Turns on the lights."],
            ["handle": "s2", "instruction": "Adds to the grocery list.", "input_description": "the items"],
        ])
        #expect(styledJSON["context"]?["writing_samples"] == ["hey!! late, 10 min"])
        #expect(styledJSON["context"]?["shortcuts"] == [
            ["handle": "s1", "instruction": "Posts to Slack.", "input_description": "the post", "use_writing_style": true],
            ["handle": "s2", "instruction": "Adds to the grocery list.", "input_description": "the items"],
        ])
        // Round trip.
        let decoded = try JSONDecoder().decode(ChatRequestBody.self, from: try styled.encodedBody())
        #expect(decoded.context == styled.context)
    }

    @Test func writingSamplesAreNormalized() {
        let long = String(repeating: "é", count: 250)
        let samples = WritingStyle.normalized(["  hi  ", "", " \n ", long, "a", "b", "c"])
        #expect(samples == ["hi", String(repeating: "é", count: 200), "a", "b"])
        #expect(WritingStyle.normalized([]) == [])
    }

    /// `Fixtures/chat_tools.json` holds every definition this app version can send. The proxy
    /// builds its list of known tool hashes from it:
    /// `python -m oko_proxy known_tools add <this file> --app-version <version>`.
    /// Regenerate it with `OKO_UPDATE_FIXTURES=1 swift test --filter toolFixtureIsCurrent`.
    @Test func toolFixtureIsCurrent() throws {
        let handles = [ChatShortcut(handle: "s1", instruction: "x", inputDescription: nil)]
        let allIntegrations = Set(ToolContract.bundled.tools.compactMap(\.integration))
        let current = JSONValue.array(ChatPrompt.tools(shortcuts: handles, integrations: allIntegrations))
        let source = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/chat_tools.json")
        if ProcessInfo.processInfo.environment["OKO_UPDATE_FIXTURES"] == "1" {
            try Data((current.jsonString(prettyPrinted: true) + "\n").utf8).write(to: source)
        }
        let fixture = try JSONValue.parse(String(decoding: try Data(contentsOf: source), as: UTF8.self))
        #expect(fixture == current, "Tool definitions changed: regenerate Fixtures/chat_tools.json and add it to the proxy's known_tools.json.")
    }

    @Test func requestBodyCarriesTheContext() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        // 2026-10-29 14:03 UTC.
        let now = Date(timeIntervalSince1970: 1_793_282_580)
        let body = ChatPrompt.requestBody(language: "pl", now: now, voicePreset: "norwid", shortcuts: shortcuts, messages: [], timeZone: utc)
        #expect(body.context == ChatContext(language: "pl", localTime: "2026-10-29T14:03", voice: "norwid", shortcuts: shortcuts))
        #expect(body.tools.last?["name"] == "run_shortcut")
    }
}

@Suite("SpotifyLink")
struct SpotifyLinkTests {
    @Test func searchEncodesTheQueryAsOnePathSegment() {
        #expect(SpotifyLink.search("Daft Punk")?.absoluteString == "https://open.spotify.com/search/Daft%20Punk")
        #expect(SpotifyLink.search("  Kult  ")?.absoluteString == "https://open.spotify.com/search/Kult")
        #expect(SpotifyLink.search("AC/DC")?.absoluteString == "https://open.spotify.com/search/AC%2FDC")
        #expect(SpotifyLink.search("what? #1 50%")?.absoluteString == "https://open.spotify.com/search/what%3F%20%231%2050%25")
        #expect(SpotifyLink.search("Łąki Łan")?.absoluteString == "https://open.spotify.com/search/%C5%81%C4%85ki%20%C5%81an")
    }

    @Test func blankQueriesHaveNoLink() {
        #expect(SpotifyLink.search("") == nil)
        #expect(SpotifyLink.search(" \n") == nil)
    }

    @Test func likedSongs() {
        #expect(SpotifyLink.likedSongs.absoluteString == "https://open.spotify.com/collection/tracks")
    }
}

@Suite("LocalDateTime")
struct LocalDateTimeTests {
    @Test func parsesDatesAndTimes() {
        #expect(LocalDateTime.parse("2026-10-30") == .date(year: 2026, month: 10, day: 30))
        #expect(LocalDateTime.parse("2026-10-30T09:05") == .dateTime(year: 2026, month: 10, day: 30, hour: 9, minute: 5))
        #expect(LocalDateTime.parse("2026-02-30") == nil)
        #expect(LocalDateTime.parse("2026-10-30T25:00") == nil)
        #expect(LocalDateTime.parse("tomorrow") == nil)
        #expect(LocalDateTime.parseTime("7:30")! == (7, 30))
        #expect(LocalDateTime.parseTime("24:00") == nil)
    }

    @Test func formatsInGivenTimeZone() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Warsaw"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date = try #require(LocalDateTime.parse("2026-10-29T14:03")?.date(in: calendar))
        #expect(LocalDateTime.string(from: date, timeZone: zone) == "2026-10-29T14:03")
        #expect(LocalDateTime.dateString(from: date, timeZone: zone) == "2026-10-29")
    }
}

@Suite("What's New policy")
struct WhatsNewPolicyTests {
    private func notes(_ last: String?, _ current: String, onboarded: Bool = true, available: [String] = ["1.1"]) -> String? {
        WhatsNewPolicy.notesVersion(lastLaunched: last, current: current, onboardingCompleted: onboarded, versionsWithNotes: available)
    }

    @Test func firstInstallShowsNothing() {
        #expect(notes(nil, "1.1", onboarded: false) == nil)
    }

    @Test func updateFromUntrackedVersionShowsCurrentNotes() {
        // 1.0 didn't record the launched version; a finished onboarding means it was used.
        #expect(notes(nil, "1.1") == "1.1")
    }

    @Test func updateShowsNotesOnce() {
        #expect(notes("1.0", "1.1") == "1.1")
        #expect(notes("1.1", "1.1") == nil)
    }

    @Test func bugFixReleaseWithoutNotesShowsNothing() {
        #expect(notes("1.1", "1.1.1") == nil)
        // Skipping straight past 1.1 still shows its notes.
        #expect(notes("1.0", "1.1.1") == "1.1")
    }

    @Test func skippedVersionsShowTheNewestNotes() {
        #expect(notes("1.0", "1.3", available: ["1.1", "1.2", "1.4"]) == "1.2")
    }

    @Test func downgradeShowsNothing() {
        #expect(notes("1.2", "1.1") == nil)
    }

    @Test func comparesNumerically() {
        #expect(WhatsNewPolicy.isNewer("1.10", than: "1.9"))
        #expect(!WhatsNewPolicy.isNewer("1.1.0", than: "1.1"))
        #expect(WhatsNewPolicy.isNewer("2", than: "1.9.9"))
    }
}
