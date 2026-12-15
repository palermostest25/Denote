import UIKit

/// Renders an `ExportDocument` as HTML and then to a paginated PDF with UIKit's print system (no web view).
enum HTMLRenderer {
    static func html(_ doc: ExportDocument) -> String {
        var body = "<h1>\(e(doc.title))</h1><p class=\"subtitle\">\(e(doc.subtitle))</p>"
        for block in doc.blocks {
            switch block {
            case .meta(let items):
                body += "<table class=\"meta\">" + items.map { "<tr><th>\(e($0.label))</th><td>\(e($0.value))</td></tr>" }.joined() + "</table>"
            case .heading(let text):
                body += "<h2>\(e(text))</h2>"
            case .paragraph(let text):
                body += "<p>\(e(text).replacingOccurrences(of: "\n", with: "<br>"))</p>"
            case .bullets(let items):
                body += "<ul>" + items.map { "<li>\(e($0))</li>" }.joined() + "</ul>"
            case .numbered(let items):
                body += "<ol>" + items.map { "<li>\(e($0))</li>" }.joined() + "</ol>"
            case .checklist(let items):
                body += "<ul class=\"check\">" + items.map { "<li>☐&nbsp;&nbsp;\(e($0))</li>" }.joined() + "</ul>"
            case .table(let header, let rows):
                body += "<table class=\"grid\"><tr>" + header.map { "<th>\(e($0))</th>" }.joined() + "</tr>"
                body += rows.map { "<tr>" + $0.map { "<td>\(e($0))</td>" }.joined() + "</tr>" }.joined() + "</table>"
            case .transcript(let lines):
                body += lines.map { line in
                    let time = line.time.map { "<span class=\"time\">\(e($0))</span> " } ?? ""
                    let speaker = line.speaker.map { "<b>\(e($0)):</b> " } ?? ""
                    return "<p class=\"line\">\(time)\(speaker)\(e(line.text))</p>"
                }.joined()
            case .note(let text):
                body += "<p class=\"note\">\(e(text))</p>"
            }
        }
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><style>
        body { font-family: -apple-system, Helvetica, Arial, sans-serif; font-size: 11pt; color: #1f2937; line-height: 1.45; }
        h1 { font-size: 22pt; margin: 0 0 2pt 0; color: #111827; }
        .subtitle { font-size: 13pt; color: #6b7280; margin: 0 0 14pt 0; }
        h2 { font-size: 13.5pt; color: #1f4e79; margin: 18pt 0 6pt 0; padding-bottom: 3pt; border-bottom: 1px solid #d1d5db; }
        p { margin: 0 0 7pt 0; }
        ul, ol { margin: 0 0 8pt 0; padding-left: 18pt; }
        li { margin-bottom: 4pt; }
        ul.check { list-style: none; padding-left: 4pt; }
        table { border-collapse: collapse; width: 100%; margin: 4pt 0 10pt 0; }
        table.meta th { text-align: left; width: 24%; color: #6b7280; font-weight: 600; padding: 2pt 8pt 2pt 0; vertical-align: top; }
        table.meta td { padding: 2pt 0; }
        table.grid th { background: #eef2f7; text-align: left; font-weight: 600; }
        table.grid th, table.grid td { border: 1px solid #c7cdd6; padding: 5pt 6pt; vertical-align: top; }
        .line { margin-bottom: 6pt; }
        .time { color: #9ca3af; font-size: 9.5pt; font-family: Menlo, monospace; }
        .note { color: #6b7280; font-size: 9pt; font-style: italic; margin-top: 16pt; }
        </style></head><body>\(body)</body></html>
        """
    }

    static func e(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

@MainActor
enum PDFExporter {
    /// US and Canadian users get Letter; everyone else A4.
    static var usesLetterPaper: Bool {
        ["US", "CA", "MX", "PH"].contains(Locale.current.region?.identifier ?? "")
    }

    static func pdf(_ doc: ExportDocument) -> Data {
        let paper = usesLetterPaper ? CGRect(x: 0, y: 0, width: 612, height: 792) : CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
        let renderer = FooterPageRenderer(footer: doc.title)
        renderer.footerHeight = 28
        renderer.headerHeight = 12
        let formatter = UIMarkupTextPrintFormatter(markupText: HTMLRenderer.html(doc))
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        renderer.setValue(NSValue(cgRect: paper), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: paper.insetBy(dx: 50, dy: 40)), forKey: "printableRect")

        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, paper, [kCGPDFContextTitle as String: doc.title, kCGPDFContextCreator as String: "Denote"])
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        let bounds = UIGraphicsGetPDFContextBounds()
        for page in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: page, in: bounds)
        }
        UIGraphicsEndPDFContext()
        return data as Data
    }
}

/// Adds "Title · Page N of M" at the bottom of each page.
private final class FooterPageRenderer: UIPrintPageRenderer {
    let footer: String

    init(footer: String) {
        self.footer = footer
        super.init()
    }

    override func drawFooterForPage(at pageIndex: Int, in footerRect: CGRect) {
        let text = "\(footer)  ·  Page \(pageIndex + 1) of \(numberOfPages)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8.5),
            .foregroundColor: UIColor.gray,
        ]
        let size = text.size(withAttributes: attributes)
        let point = CGPoint(x: footerRect.midX - size.width / 2, y: footerRect.midY - size.height / 2)
        text.draw(at: point, withAttributes: attributes)
    }
}

/// Writes a document in the chosen format to a temporary file named after the recording.
@MainActor
enum DocumentExporter {
    static func export(_ doc: ExportDocument, format: ExportFormat, fileName: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("denote-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName + "." + format.fileExtension)
        let data: Data
        switch format {
        case .pdf: data = PDFExporter.pdf(doc)
        case .docx: data = DocxWriter.make(doc, letterPaper: PDFExporter.usesLetterPaper)
        case .markdown: data = Data(DocumentTextRenderer.markdown(doc).utf8)
        case .text: data = Data(DocumentTextRenderer.plainText(doc).utf8)
        }
        try data.write(to: url, options: .atomic)
        return url
    }
}
