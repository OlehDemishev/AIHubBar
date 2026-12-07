import AppKit
import PDFKit

/// «Прочитать вслух» for a document (docs/specs/SPEC-companion-acts.md §6): the words of a PDF or a Word file, taken
/// out on this Mac by the system's own readers. Like any text read aloud, they go to the voice only.
extension CompanionReading {
    /// The documents read by their extension, and the biggest one opened.
    nonisolated static let documentTypes: [String: NSAttributedString.DocumentType?] = [
        "pdf": nil, "docx": .officeOpenXML, "doc": .docFormat, "rtf": .rtf, "odt": .openDocument,
    ]
    nonisolated static let largestDocument = 30_000_000

    /// A PDF or a Word file by its name and size, without opening it.
    nonisolated static func isDocument(_ url: URL) -> Bool {
        guard documentTypes[url.pathExtension.lowercased()] != nil,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let size = values.fileSize else { return false }
        return size > 0 && size <= largestDocument
    }

    /// Whether «Прочитать вслух» is offered for the file: a document by its name, a text file by its content.
    nonisolated static func readable(_ url: URL) -> Bool { isDocument(url) || text(of: url) != nil }

    /// The document's words, as far as it is read at once; nil — locked, a scan without text, not such a file.
    nonisolated static func document(_ url: URL) -> String? {
        guard isDocument(url), let type = documentTypes[url.pathExtension.lowercased()] else { return nil }
        var text = ""
        if let type {
            // Never by guessing the type: an HTML reader would load what the file points at.
            text = (try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil))?.string ?? ""
        } else {
            guard let pdf = PDFDocument(url: url), !pdf.isLocked else { return nil }
            // Page by page, only as far as it reads: a book is not taken out whole.
            for index in 0..<pdf.pageCount where text.count <= longest {
                if let page = pdf.page(at: index)?.string, !page.isEmpty { text += page + "\n" }
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
}
