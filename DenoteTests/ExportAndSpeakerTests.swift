import XCTest
@testable import Denote

final class CitationStripTests: XCTestCase {
    func testRemovesInlineSegmentCitations() {
        XCTAssertEqual(Citations.strip("We ship on Friday [S12]."), "We ship on Friday.")
        XCTAssertEqual(Citations.strip("Budget agreed [S3, S4] and approved (S7)."), "Budget agreed and approved.")
        XCTAssertEqual(Citations.strip("See [R2:S14] for details"), "See for details")
        XCTAssertEqual(Citations.strip("Range [S3–S9] covered"), "Range covered")
        XCTAssertEqual(Citations.strip("Plain text stays"), "Plain text stays")
        XCTAssertEqual(Citations.strip("Version [2] is fine"), "Version [2] is fine")
    }

    func testExportedMarkdownHasNoCitations() {
        let notes = GeneratedNotes(title: "Sync", summary: "Agreed the plan [S1].", keyPoints: ["Point [S2]"],
                                   actionItems: [ActionItem(task: "Send deck [S3]", owner: "Sam", sourceSegmentIds: [3])])
        let md = Exporter.markdown(title: "Sync", date: Date(), duration: 60,
                                   notes: NoteVersion(isManualEdit: false, notes: notes), segments: [], bookmarks: [])
        XCTAssertFalse(md.contains("[S"))
        XCTAssertTrue(md.contains("Agreed the plan."))
    }
}

final class SpeakerDetectorTests: XCTestCase {
    func testParsesTurns() {
        let text = #"Sure! {"turns":[{"start":1,"end":3,"speaker":"Speaker 1"},{"start":4,"end":4,"speaker":" Alice "},{"start":"S5","end":"S6","speaker":"Speaker 1"}]}"#
        let labels = SpeakerDetector.parse(text, validIds: Set(1...6))
        XCTAssertEqual(labels[1], "Speaker 1")
        XCTAssertEqual(labels[3], "Speaker 1")
        XCTAssertEqual(labels[4], "Alice")
        XCTAssertEqual(labels[6], "Speaker 1")
    }

    func testParsesMapAndIgnoresUnknownIds() {
        let labels = SpeakerDetector.parse(#"{"S1":"Speaker 1","2":"Speaker 2","99":"Ghost"}"#, validIds: [1, 2])
        XCTAssertEqual(labels, [1: "Speaker 1", 2: "Speaker 2"])
    }

    func testFillsGapsWithPreviousSpeaker() {
        let filled = SpeakerDetector.fillGaps([1: "A", 4: "B"], ids: [1, 2, 3, 4, 5])
        XCTAssertEqual(filled, [1: "A", 2: "A", 3: "A", 4: "B", 5: "B"])
    }

    func testDetectAcrossChunksSharesKnownSpeakers() async throws {
        let segments = Fixtures.segments(40, wordsEach: 30)
        var prompts: [String] = []
        let detector = SpeakerDetector(budgetChars: 2000) { messages in
            let user = messages.last?.content ?? ""
            prompts.append(user)
            let ids = user.matches(of: #/\[S(\d+) /#).compactMap { Int($0.1) }
            let turns = ids.map { #"{"start":\#($0),"end":\#($0),"speaker":"\#($0 % 2 == 0 ? "Speaker 2" : "Speaker 1")"}"# }
            return #"{"turns":[\#(turns.joined(separator: ","))]}"#
        }
        let labels = try await detector.detect(segments: segments)
        XCTAssertEqual(labels.count, 40)
        XCTAssertEqual(labels[1], "Speaker 1")
        XCTAssertEqual(labels[2], "Speaker 2")
        XCTAssertGreaterThan(prompts.count, 1)
        XCTAssertTrue(prompts.last?.contains("Speakers identified in earlier parts") ?? false)
    }

    func testDetectFailsWhenNothingLabelled() async {
        let detector = SpeakerDetector(budgetChars: 4000) { _ in "I can't do that." }
        do {
            _ = try await detector.detect(segments: Fixtures.segments(3))
            XCTFail("expected an error")
        } catch {}
    }
}

final class DocumentExportTests: XCTestCase {
    private func source(withNotes: Bool = true, speakers: Bool = true) -> ExportSource {
        var segments = [
            TranscriptSegment(id: 1, start: 0, end: 4, text: "Welcome everyone, let's start."),
            TranscriptSegment(id: 2, start: 4, end: 8, text: "First item is the launch date."),
            TranscriptSegment(id: 3, start: 8, end: 12, text: "I think Friday works <for> me & the team."),
        ]
        if speakers {
            segments[0].speaker = "Alice"; segments[1].speaker = "Alice"; segments[2].speaker = "Bob"
        }
        let notes = GeneratedNotes(title: "Launch planning", summary: "The team agreed to launch on Friday [S3].",
                                   keyPoints: ["Launch date discussed"], decisions: ["Launch on Friday"],
                                   actionItems: [ActionItem(task: "Prepare release notes", owner: "Bob", dueDate: "Thursday"),
                                                 ActionItem(task: "Book the room")],
                                   openQuestions: ["Who announces it?"])
        return ExportSource(title: "Recording – 15 Dec", date: Date(timeIntervalSince1970: 1_765_800_000), duration: 754,
                            notes: withNotes ? NoteVersion(isManualEdit: false, model: "test-model", notes: notes) : nil,
                            segments: segments, bookmarks: [Bookmark(time: 5, label: "Launch")],
                            speakers: speakers ? ["Alice", "Bob"] : [])
    }

    func testMinutesHaveAttendeesActionTableAndCleanText() {
        let doc = DocumentBuilder.build(source(), template: .minutes, options: ExportOptions())
        XCTAssertEqual(doc.title, "Launch planning", "AI title replaces the default recording title")
        XCTAssertEqual(doc.subtitle, "Meeting Minutes")
        guard case .meta(let meta) = doc.blocks.first else { return XCTFail("meta first") }
        XCTAssertEqual(meta.first { $0.label == "Attendees" }?.value, "Alice, Bob")
        XCTAssertTrue(doc.blocks.contains(.table(header: ["#", "Action", "Owner", "Due"],
                                                 rows: [["1", "Prepare release notes", "Bob", "Thursday"], ["2", "Book the room", "—", "—"]])))
        XCTAssertTrue(doc.blocks.contains(.paragraph("The team agreed to launch on Friday.")))
        XCTAssertFalse(doc.blocks.contains { if case .transcript = $0 { return true } else { return false } })
    }

    func testTranscriptMergesConsecutiveSpeakerLines() {
        let lines = DocumentBuilder.transcriptLines(source().segments, timestamps: true)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].speaker, "Alice")
        XCTAssertEqual(lines[0].time, "0:00")
        XCTAssertTrue(lines[0].text.contains("launch date"))
        XCTAssertNil(DocumentBuilder.transcriptLines(source().segments, timestamps: false)[0].time)
    }

    func testMissingNotesFallsBackToTranscript() {
        let doc = DocumentBuilder.build(source(withNotes: false), template: .brief, options: ExportOptions())
        XCTAssertTrue(doc.blocks.contains { if case .note = $0 { return true } else { return false } })
        XCTAssertTrue(doc.blocks.contains { if case .transcript = $0 { return true } else { return false } })
    }

    func testTextRenderers() {
        let doc = DocumentBuilder.build(source(), template: .detailed, options: ExportOptions(includeTranscript: true))
        let md = DocumentTextRenderer.markdown(doc)
        XCTAssertTrue(md.contains("## Action Items"))
        XCTAssertTrue(md.contains("| Prepare release notes | Bob | Thursday |"))
        XCTAssertTrue(md.contains("**Bob:**"))
        XCTAssertFalse(md.contains("[S3]"))
        let text = DocumentTextRenderer.plainText(doc)
        XCTAssertTrue(text.contains("ACTION ITEMS"))
    }

    func testCRC32KnownValue() {
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testDocxIsAZipWithWellFormedParts() throws {
        let doc = DocumentBuilder.build(source(), template: .minutes, options: ExportOptions(includeTranscript: true))
        let data = DocxWriter.make(doc)
        XCTAssertEqual(Array(data.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertEqual(Array(data.suffix(22).prefix(4)), [0x50, 0x4B, 0x05, 0x06], "end of central directory")
        let xml = DocxWriter.documentXML(doc, letterPaper: false)
        let parser = XMLParser(data: Data(xml.utf8))
        XCTAssertTrue(parser.parse(), "document.xml must be well-formed: \(String(describing: parser.parserError))")
        XCTAssertTrue(xml.contains("&lt;for&gt; me &amp; the team"))
        XCTAssertTrue(xml.contains("Prepare release notes"))
        writeSample(data, name: "minutes.docx")
    }

    func testXMLEscapingDropsControlCharacters() {
        XCTAssertEqual(DocxWriter.escape("a\u{0001}b<c>&\"d\""), "ab&lt;c&gt;&amp;&quot;d&quot;")
    }

    @MainActor
    func testPDFRenders() throws {
        let doc = DocumentBuilder.build(source(), template: .minutes, options: ExportOptions(includeTranscript: true))
        let data = PDFExporter.pdf(doc)
        XCTAssertEqual(String(data: data.prefix(5), encoding: .ascii), "%PDF-")
        XCTAssertGreaterThan(data.count, 1000)
        writeSample(data, name: "minutes.pdf")
        let url = try DocumentExporter.export(doc, format: .docx, fileName: "Launch – Minutes")
        XCTAssertEqual(url.pathExtension, "docx")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    /// CI collects these so the generated files can be opened and checked by hand.
    private func writeSample(_ data: Data, name: String) {
        guard let dir = ProcessInfo.processInfo.environment["DENOTE_SAMPLES_DIR"], !dir.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }
}

@MainActor
final class RecordingSpeakerTests: XCTestCase {
    func testRenameAndMergeSpeakers() throws {
        let container = try ModelContainerFactory.make(inMemory: true)
        let recording = Recording(title: "T", source: .imported, audioFiles: [], captureState: .complete)
        container.mainContext.insert(recording)
        recording.originalTranscript = [
            TranscriptSegment(id: 1, start: 0, end: 1, text: "a", speaker: "Speaker 1"),
            TranscriptSegment(id: 2, start: 1, end: 2, text: "b", speaker: "Speaker 2"),
            TranscriptSegment(id: 3, start: 2, end: 3, text: "c", speaker: "Speaker 1"),
        ]
        XCTAssertEqual(recording.speakerNames, ["Speaker 1", "Speaker 2"])
        recording.renameSpeaker("Speaker 1", to: "Alice")
        XCTAssertEqual(recording.speakerNames, ["Alice", "Speaker 2"])
        recording.renameSpeaker("Speaker 2", to: "Alice")
        XCTAssertEqual(recording.speakerNames, ["Alice"])
        XCTAssertFalse(recording.hasTranscriptEdits, "speaker labels don't count as transcript edits")
        recording.updateSpeakers { _ in nil }
        XCTAssertTrue(recording.speakerNames.isEmpty)
    }
}
