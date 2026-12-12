import Foundation
import Testing
@testable import OkoKit

@Suite("AnthropicSSEParser")
struct AnthropicSSEParserTests {
    static func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/sse/\(name)", withExtension: "txt"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func events(_ name: String) throws -> [AnthropicStreamEvent] {
        var parser = AnthropicSSEParser()
        var events: [AnthropicStreamEvent] = []
        for line in SSELineSplitter.lines(of: try fixture(name)) {
            events += parser.feed(line: line)
        }
        events += parser.finish()
        return events
    }

    @Test func thinkingBlocksStreamAndRoundTrip() throws {
        let lines = [
            #"data: {"type":"message_start","message":{"id":"m"}}"#, "",
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#, "",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Jutro to "}}"#, "",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"wtorek."}}"#, "",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig"}}"#, "",
            #"data: {"type":"content_block_stop","index":0}"#, "",
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"redacted_thinking","data":"secret"}}"#, "",
            #"data: {"type":"content_block_stop","index":1}"#, "",
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"thinking","thinking":"","signature":"only"}}"#, "",
            #"data: {"type":"content_block_stop","index":2}"#, "",
            #"data: {"type":"content_block_start","index":3,"content_block":{"type":"text","text":""}}"#, "",
            #"data: {"type":"content_block_delta","index":3,"delta":{"type":"text_delta","text":"Dodaję."}}"#, "",
            #"data: {"type":"content_block_stop","index":3}"#, "",
            #"data: {"type":"message_stop"}"#, "",
        ]
        var parser = AnthropicSSEParser()
        let events = lines.flatMap { parser.feed(line: $0) }
        #expect(events.contains(.thinkingStart(index: 0)))
        #expect(events.contains(.thinkingDelta(index: 0, text: "Jutro to ")))
        #expect(events.contains(.thinkingEnd(index: 0)))
        // Thinking is never speakable text.
        #expect(events.compactMap { event -> String? in
            if case .textDelta(_, let text) = event { return text }
            return nil
        } == ["Dodaję."])
        let expected: [ContentBlock] = [
            .thinking(ThinkingBlock(thinking: "Jutro to wtorek.", signature: "sig")),
            .redactedThinking(data: "secret"),
            .thinking(ThinkingBlock(thinking: "", signature: "only")),
            .text("Dodaję."),
        ]
        #expect(parser.assembledMessage().content == expected)
        let data = try JSONEncoder().encode(expected)
        #expect(try JSONDecoder().decode([ContentBlock].self, from: data) == expected)
    }

    @Test func textOnlyReply() throws {
        let events = try Self.events("text_only")
        let deltas = events.compactMap { event -> String? in
            if case .textDelta(_, let text) = event { return text }
            return nil
        }
        #expect(deltas == ["Jutro masz ", "dwa spotkania."])
        guard case .messageStop(let message, let stop) = events.last else {
            Issue.record("missing message_stop")
            return
        }
        #expect(stop == "end_turn")
        #expect(message.content == [.text("Jutro masz dwa spotkania.")])
    }

    @Test func singleToolUseWithSplitJSON() throws {
        let events = try Self.events("single_tool_use")
        let ready = events.compactMap { event -> ToolUseBlock? in
            if case .toolUseReady(_, let block, true) = event { return block }
            return nil
        }
        #expect(ready == [ToolUseBlock(id: "toolu_01", name: "set_timer", input: ["duration_seconds": 300])])
        guard case .messageStop(let message, let stop) = events.last else {
            Issue.record("missing message_stop")
            return
        }
        #expect(stop == "tool_use")
        #expect(message.content.count == 1)
    }

    @Test func textPlusParallelToolsAndEmptyInput() throws {
        let events = try Self.events("text_and_parallel_tools")
        let ready = events.compactMap { event -> ToolUseBlock? in
            if case .toolUseReady(_, let block, _) = event { return block }
            return nil
        }
        #expect(ready.map(\.name) == ["list_alarms", "query_events"])
        #expect(ready[0].input == .object([:]))
        #expect(ready[1].input["from"]?.stringValue == "2026-10-30T00:00")
        guard case .messageStop(let message, _) = events.last else {
            Issue.record("missing message_stop")
            return
        }
        #expect(message.content.count == 3)
        #expect(message.content.first == .text("Sprawdzam."))
    }

    @Test func errorMidStream() throws {
        let events = try Self.events("error_mid_stream")
        #expect(events.contains(.error(type: "overloaded_error", message: "Overloaded")))
        #expect(!events.contains { if case .messageStop = $0 { true } else { false } })
    }

    @Test func crlfLineEndings() throws {
        let events = try Self.events("crlf")
        #expect(events.contains(.textDelta(index: 0, text: "Hi.")))
        #expect(events.contains { if case .messageStop = $0 { true } else { false } })
    }

    @Test func dispatchesWithoutBlankLines() {
        // Some line splitters drop empty lines; a new `event:` line must still dispatch.
        var parser = AnthropicSSEParser()
        var events: [AnthropicStreamEvent] = []
        for line in [
            "event: content_block_start",
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            "event: content_block_delta",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"A"}}"#,
        ] {
            events += parser.feed(line: line)
        }
        events += parser.finish()
        #expect(events == [.textStart(index: 0), .textDelta(index: 0, text: "A")])
    }

    @Test func truncatedMessageKeepsOnlyCompletedTools() {
        var parser = AnthropicSSEParser()
        let lines = [
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#, "",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Ok."}}"#, "",
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t1","name":"set_timer"}}"#, "",
            #"data: {"type":"content_block_stop","index":1}"#, "",
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"t2","name":"set_alarm"}}"#, "",
        ]
        for line in lines { _ = parser.feed(line: line) }
        let message = parser.assembledMessage()
        #expect(message.content.count == 2)
        #expect(message.content.last?.toolUse?.id == "t1")
    }
}
