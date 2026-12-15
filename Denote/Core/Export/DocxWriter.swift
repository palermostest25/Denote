import Foundation

/// Minimal ZIP writer (stored entries, no compression) — enough for .docx packages.
struct ZipWriter {
    private struct Entry {
        var name: Data
        var crc: UInt32
        var size: UInt32
        var offset: UInt32
    }

    private var data = Data()
    private var entries: [Entry] = []

    mutating func add(_ path: String, _ contents: Data) {
        let name = Data(path.utf8)
        let crc = CRC32.checksum(contents)
        let offset = UInt32(data.count)
        // Local file header
        append32(0x0403_4B50)
        append16(20)          // version needed
        append16(0x0800)      // UTF-8 names
        append16(0)           // stored
        append16(0); append16(0x21) // time 00:00, date 1980-01-01
        append32(crc)
        append32(UInt32(contents.count))
        append32(UInt32(contents.count))
        append16(UInt16(name.count))
        append16(0)
        data.append(name)
        data.append(contents)
        entries.append(Entry(name: name, crc: crc, size: UInt32(contents.count), offset: offset))
    }

    mutating func add(_ path: String, _ text: String) {
        add(path, Data(text.utf8))
    }

    mutating func finish() -> Data {
        let centralStart = UInt32(data.count)
        for entry in entries {
            append32(0x0201_4B50)
            append16(20)        // version made by
            append16(20)        // version needed
            append16(0x0800)
            append16(0)
            append16(0); append16(0x21)
            append32(entry.crc)
            append32(entry.size)
            append32(entry.size)
            append16(UInt16(entry.name.count))
            append16(0)         // extra
            append16(0)         // comment
            append16(0)         // disk
            append16(0)         // internal attrs
            append32(0)         // external attrs
            append32(entry.offset)
            data.append(entry.name)
        }
        let centralSize = UInt32(data.count) - centralStart
        append32(0x0605_4B50)
        append16(0); append16(0)
        append16(UInt16(entries.count)); append16(UInt16(entries.count))
        append32(centralSize)
        append32(centralStart)
        append16(0)
        return data
    }

    private mutating func append16(_ value: UInt16) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private mutating func append32(_ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

/// Renders an `ExportDocument` as a Word (.docx) file using plain WordprocessingML.
enum DocxWriter {
    /// Usable text width in twips for the page and margins below.
    private static func contentWidth(letter: Bool) -> Int { (letter ? 12240 : 11906) - 2 * 1134 }

    static func make(_ doc: ExportDocument, date: Date = Date(), letterPaper: Bool = false) -> Data {
        var zip = ZipWriter()
        zip.add("[Content_Types].xml", contentTypes)
        zip.add("_rels/.rels", rootRels)
        zip.add("word/_rels/document.xml.rels", documentRels)
        zip.add("word/document.xml", documentXML(doc, letterPaper: letterPaper))
        zip.add("word/styles.xml", styles)
        zip.add("docProps/core.xml", coreXML(title: doc.title, date: date))
        return zip.finish()
    }

    static func documentXML(_ doc: ExportDocument, letterPaper: Bool) -> String {
        var body = ""
        body += paragraph(doc.title, style: "Title")
        body += paragraph(doc.subtitle, style: "Subtitle")
        let width = contentWidth(letter: letterPaper)
        for block in doc.blocks {
            switch block {
            case .meta(let items):
                body += table(rows: items.map { [$0.label, $0.value] }, header: nil, widths: [width * 25 / 100, width * 75 / 100],
                              boldFirstColumn: true, borders: false)
            case .heading(let text):
                body += paragraph(text, style: "Heading1")
            case .paragraph(let text):
                for line in text.components(separatedBy: "\n") where !line.isEmpty { body += paragraph(line) }
            case .bullets(let items):
                for item in items { body += listItem("•", item) }
            case .numbered(let items):
                for (index, item) in items.enumerated() { body += listItem("\(index + 1).", item) }
            case .checklist(let items):
                for item in items { body += listItem("☐", item) }
            case .table(let header, let rows):
                body += table(rows: rows, header: header, widths: columnWidths(header, total: width),
                              boldFirstColumn: false, borders: true)
            case .transcript(let lines):
                for line in lines { body += transcriptLine(line) }
            case .note(let text):
                body += paragraph(text, style: "Note")
            }
        }
        let size = letterPaper ? #"<w:pgSz w:w="12240" w:h="15840"/>"# : #"<w:pgSz w:w="11906" w:h="16838"/>"#
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body>\(body)<w:sectPr>\(size)<w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>
        """
    }

    // MARK: Pieces

    private static func run(_ text: String, bold: Bool = false, color: String? = nil) -> String {
        var props = ""
        if bold { props += "<w:b/>" }
        if let color { props += "<w:color w:val=\"\(color)\"/>" }
        let rPr = props.isEmpty ? "" : "<w:rPr>\(props)</w:rPr>"
        return "<w:r>\(rPr)<w:t xml:space=\"preserve\">\(escape(text))</w:t></w:r>"
    }

    private static func paragraph(_ text: String, style: String? = nil) -> String {
        let pPr = style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? ""
        return "<w:p>\(pPr)\(run(text))</w:p>"
    }

    private static func listItem(_ marker: String, _ text: String) -> String {
        "<w:p><w:pPr><w:pStyle w:val=\"ListItem\"/><w:ind w:left=\"425\" w:hanging=\"425\"/></w:pPr>\(run(marker))<w:r><w:tab/></w:r>\(run(text))</w:p>"
    }

    private static func transcriptLine(_ line: ExportDocument.TranscriptLine) -> String {
        var runs = ""
        if let time = line.time { runs += run(time + "  ", color: "808080") }
        if let speaker = line.speaker { runs += run(speaker + ": ", bold: true) }
        runs += run(line.text)
        return "<w:p><w:pPr><w:pStyle w:val=\"TranscriptLine\"/></w:pPr>\(runs)</w:p>"
    }

    private static func columnWidths(_ header: [String], total: Int) -> [Int] {
        // "#" columns stay narrow; the action/text column gets the most room.
        let weights = header.map { h -> Int in
            switch h {
            case "#": return 6
            case "Action", "Task": return 56
            default: return 19
            }
        }
        let sum = max(weights.reduce(0, +), 1)
        return weights.map { total * $0 / sum }
    }

    private static func table(rows: [[String]], header: [String]?, widths: [Int], boldFirstColumn: Bool, borders: Bool) -> String {
        let border = borders ? "single" : "nil"
        let borderXML = ["top", "left", "bottom", "right", "insideH", "insideV"].map {
            "<w:\($0) w:val=\"\(border)\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\"/>"
        }.joined()
        var xml = "<w:tbl><w:tblPr><w:tblW w:w=\"\(widths.reduce(0, +))\" w:type=\"dxa\"/><w:tblBorders>\(borderXML)</w:tblBorders><w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:top w:w=\"60\" w:type=\"dxa\"/><w:left w:w=\"100\" w:type=\"dxa\"/><w:bottom w:w=\"60\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>"
        xml += widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        xml += "</w:tblGrid>"
        func row(_ cells: [String], isHeader: Bool) -> String {
            var r = "<w:tr>" + (isHeader ? "<w:trPr><w:tblHeader/></w:trPr>" : "")
            for (index, width) in widths.enumerated() {
                let text = index < cells.count ? cells[index] : ""
                let shade = isHeader ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"EEF2F7\"/>" : ""
                let bold = isHeader || (boldFirstColumn && index == 0)
                r += "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>\(shade)</w:tcPr><w:p><w:pPr><w:pStyle w:val=\"TableText\"/></w:pPr>\(run(text, bold: bold))</w:p></w:tc>"
            }
            return r + "</w:tr>"
        }
        if let header { xml += row(header, isHeader: true) }
        for cells in rows { xml += row(cells, isHeader: false) }
        xml += "</w:tbl>"
        // Word expects a paragraph between a table and whatever follows.
        return xml + "<w:p><w:pPr><w:pStyle w:val=\"TableText\"/></w:pPr></w:p>"
    }

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out += " "
            default:
                // XML 1.0 forbids most control characters.
                if scalar.value < 0x20 || (0xFFFE...0xFFFF).contains(scalar.value) { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func coreXML(title: String, date: Date) -> String {
        let stamp = ISO8601DateFormatter().string(from: date)
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>\(escape(title))</dc:title><dc:creator>Denote</dc:creator><dcterms:created xsi:type="dcterms:W3CDTF">\(stamp)</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">\(stamp)</dcterms:modified></cp:coreProperties>
        """
    }

    private static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
    """

    private static let rootRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>
    """

    private static let documentRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
    """

    private static let styles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" w:cs="Calibri"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="120" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style><w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="40"/></w:pPr><w:rPr><w:b/><w:color w:val="111827"/><w:sz w:val="44"/><w:szCs w:val="44"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Subtitle"><w:name w:val="Subtitle"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="240"/></w:pPr><w:rPr><w:color w:val="6B7280"/><w:sz w:val="26"/><w:szCs w:val="26"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="280" w:after="100"/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:color w:val="1F4E79"/><w:sz w:val="28"/><w:szCs w:val="28"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="ListItem"><w:name w:val="List Item"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="60"/></w:pPr></w:style><w:style w:type="paragraph" w:styleId="TableText"><w:name w:val="Table Text"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="0"/></w:pPr></w:style><w:style w:type="paragraph" w:styleId="TranscriptLine"><w:name w:val="Transcript Line"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="100"/></w:pPr></w:style><w:style w:type="paragraph" w:styleId="Note"><w:name w:val="Note"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:before="240"/></w:pPr><w:rPr><w:i/><w:color w:val="6B7280"/><w:sz w:val="18"/><w:szCs w:val="18"/></w:rPr></w:style></w:styles>
    """
}
