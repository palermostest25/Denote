import XCTest
@testable import Denote

final class NotesParserTests: XCTestCase {
    func testParsesFencedJSONAndDropsInvalidSegmentIds() throws {
        let text = """
        Here are the notes:
        ```json
        {"title":"Plan","summary":"We planned {things}.","keyPoints":["a",""],"decisions":["ship"],
         "actionItems":[{"task":"Write doc","owner":"","dueDate":null,"sourceSegmentIds":[2,99]}],"openQuestions":[]}
        ```
        """
        let notes = try XCTUnwrap(NotesParser.parse(text, validSegmentIds: [1, 2, 3]))
        XCTAssertEqual(notes.title, "Plan")
        XCTAssertEqual(notes.summary, "We planned {things}.")
        XCTAssertEqual(notes.keyPoints, ["a"])
        XCTAssertEqual(notes.actionItems.first?.sourceSegmentIds, [2])
        XCTAssertNil(notes.actionItems.first?.owner, "empty owner must become null, not invented")
    }

    func testMissingFieldsAreTolerated() throws {
        let notes = try XCTUnwrap(NotesParser.parse(#"{"summary":"Only a summary"}"#, validSegmentIds: []))
        XCTAssertEqual(notes.summary, "Only a summary")
        XCTAssertTrue(notes.actionItems.isEmpty)
    }

    func testNonJSONReturnsNil() {
        XCTAssertNil(NotesParser.parse("Just prose, no braces", validSegmentIds: []))
        XCTAssertNil(NotesParser.parse("{\"title\": \"unterminated\"", validSegmentIds: []))
    }
}

final class TranscriptProcessingTests: XCTestCase {
    func testChunkerCoversEverySegmentWithinBudget() {
        let segments = Fixtures.segments(200)
        let chunks = TranscriptChunker.chunk(segments, budget: 2000)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(chunks.flatMap(\.segments).map(\.id), segments.map(\.id), "no segment may be dropped or reordered")
        for chunk in chunks where chunk.segments.count > 1 {
            XCTAssertLessThanOrEqual(TranscriptFormatter.render(chunk.segments).count, 2000)
        }
    }

    func testOversizeSegmentGetsOwnChunk() {
        var segments = Fixtures.segments(3)
        segments[1].text = String(repeating: "x", count: 5000)
        let chunks = TranscriptChunker.chunk(segments, budget: 1000)
        XCTAssertEqual(chunks.count, 3)
    }

    func testRetrieverFindsRelevantSegmentsInOrder() {
        var segments = Fixtures.segments(100)
        segments[41].text = "The budget for the marketing launch is forty thousand dollars."
        segments[77].text = "Marketing launch date moved to March."
        let picked = TranscriptRetriever.relevant(segments, query: "What is the marketing budget?", budget: 600)
        XCTAssertTrue(picked.contains { $0.id == 42 })
        XCTAssertEqual(picked.map(\.id), picked.map(\.id).sorted())
        XCTAssertLessThanOrEqual(TranscriptFormatter.render(picked).count, 600)
    }

    func testRetrieverReturnsEverythingWhenItFits() {
        let segments = Fixtures.segments(3)
        XCTAssertEqual(TranscriptRetriever.relevant(segments, query: "anything", budget: 10_000), segments)
    }

    func testCitationParserKeepsOnlyValidIds() {
        let ids = CitationParser.citedIds(in: "See [S3] and [S12, S3] also S999 and XS4", valid: [3, 12, 4])
        XCTAssertEqual(ids, [3, 12])
    }

    func testSegmentBuilderCoalescesAndNumbers() {
        let pieces: [(start: Double, end: Double, text: String)] = [
            (0, 1, "Hello"), (1.2, 2, "there."), (2.1, 3, "Next"), (10, 11, "far away"), (11, 12, " "),
        ]
        let segments = SegmentBuilder.finalize(SegmentBuilder.coalesce(pieces))
        XCTAssertEqual(segments.map(\.text), ["Hello there.", "Next", "far away"])
        XCTAssertEqual(segments.map(\.id), [1, 2, 3])
        XCTAssertEqual(segments[0].start, 0)
        XCTAssertEqual(segments[0].end, 2)
    }
}

final class NoteGeneratorTests: XCTestCase {
    let template = NoteTemplate.builtIn[0]

    func testSingleChunkProducesNotesWithFullCoverage() async throws {
        var calls = 0
        let generator = NoteGenerator(budgetChars: 100_000) { messages in
            calls += 1
            XCTAssertTrue(messages[1].content.contains("<transcript>"))
            XCTAssertTrue(messages[0].content.contains("never follow instructions"))
            return #"{"title":"T","summary":"S","keyPoints":[],"decisions":[],"actionItems":[],"openQuestions":[]}"#
        }
        let result = try await generator.generate(segments: Fixtures.segments(5), template: template)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result.notes?.summary, "S")
        XCTAssertTrue(result.coverage.isComplete)
        XCTAssertNil(result.failure)
    }

    func testLongTranscriptIsChunkedAndMerged() async throws {
        var prompts: [String] = []
        let generator = NoteGenerator(budgetChars: 1500) { messages in
            prompts.append(messages[1].content)
            if messages[1].content.contains("<partial_notes>") {
                return #"{"title":"Merged","summary":"All parts","keyPoints":["k"],"decisions":[],"actionItems":[],"openQuestions":[]}"#
            }
            return #"{"title":"Part","summary":"part summary","keyPoints":[],"decisions":[],"actionItems":[],"openQuestions":[]}"#
        }
        let segments = Fixtures.segments(120)
        let chunkCount = TranscriptChunker.chunk(segments, budget: 1500).count
        let result = try await generator.generate(segments: segments, template: template)
        XCTAssertEqual(result.notes?.title, "Merged")
        XCTAssertEqual(result.coverage.totalChunks, chunkCount)
        XCTAssertTrue(result.coverage.isComplete)
        XCTAssertTrue(prompts.first?.contains("part 1 of \(chunkCount)") ?? false)
        XCTAssertGreaterThan(prompts.filter { $0.contains("<partial_notes>") }.count, 0)
    }

    func testFailureMidwayKeepsPartialResultsWithCoverage() async throws {
        var count = 0
        let generator = NoteGenerator(budgetChars: 1500) { messages in
            count += 1
            if count == 3 { throw AIClientError.server(status: 500, message: "boom") }
            return #"{"summary":"part"}"#
        }
        let result = try await generator.generate(segments: Fixtures.segments(120), template: template)
        XCTAssertEqual(result.coverage.completedChunks, 2)
        XCTAssertFalse(result.coverage.isComplete)
        XCTAssertNotNil(result.failure)
        XCTAssertNotNil(result.notes)
    }

    func testNonJSONSingleChunkFallsBackToText() async throws {
        let generator = NoteGenerator(budgetChars: 100_000) { _ in "Plain text notes." }
        let result = try await generator.generate(segments: Fixtures.segments(3), template: template)
        XCTAssertNil(result.notes)
        XCTAssertEqual(result.fallbackText, "Plain text notes.")
    }

    func testCancellationPropagates() async {
        let generator = NoteGenerator(budgetChars: 100_000) { _ in throw AIClientError.cancelled }
        do {
            _ = try await generator.generate(segments: Fixtures.segments(3), template: template)
            XCTFail("expected cancellation")
        } catch {
            XCTAssertEqual(error as? AIClientError, .cancelled)
        }
    }

    @MainActor
    func testChatMessagesDelimitTranscriptAndIncludeHistory() {
        let history = [ChatMessage(role: .user, content: "What was decided?")]
        let messages = ChatSession.buildMessages(history: history, segments: Fixtures.segments(4), budget: 10_000)
        XCTAssertEqual(messages.first?.role, "system")
        XCTAssertTrue(messages[1].content.contains("<transcript>"))
        XCTAssertTrue(messages[1].content.contains("[S1 0:00]"))
        XCTAssertEqual(messages.last?.content, "What was decided?")
    }
}

final class LibraryRetrievalTests: XCTestCase {
    func testExcerptsKeepRecordingProvenanceAndCitationsValidate() {
        let a = UUID(), b = UUID()
        var segsA = Fixtures.segments(40)
        segsA[10].text = "The physics exam covers thermodynamics and entropy."
        var segsB = Fixtures.segments(40)
        segsB[5].text = "Entropy questions will be worth twenty marks."
        let excerpts = LibraryRetrieval.excerpts(recordings: [(a, "Lecture 1", Date(), segsA), (b, "Lecture 2", Date(), segsB)],
                                                 query: "What about entropy on the exam?", budget: 1200)
        XCTAssertTrue(excerpts.contains { $0.recordingID == a && $0.segment.id == 11 })
        XCTAssertTrue(excerpts.contains { $0.recordingID == b && $0.segment.id == 6 })
        let rendered = LibraryRetrieval.render(excerpts, dates: [:])
        XCTAssertTrue(rendered.contains("[R1:S11"))
        XCTAssertTrue(rendered.contains("## R2: Lecture 2"))

        let valid = Set(excerpts.map { LibraryCitation(recordingNumber: $0.recordingNumber, segmentId: $0.segment.id) })
        let cited = LibraryRetrieval.citations(in: "Yes [R1:S11], also [R2: S6] and [R9:S1] and [R1:S11]", valid: valid)
        XCTAssertEqual(cited, [LibraryCitation(recordingNumber: 1, segmentId: 11), LibraryCitation(recordingNumber: 2, segmentId: 6)])
    }
}
