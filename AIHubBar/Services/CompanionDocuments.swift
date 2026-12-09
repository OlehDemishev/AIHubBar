import AppKit
import PDFKit
import Vision

/// «Прочитать вслух» for a document (docs/specs/SPEC-companion-acts.md §6): the words of a PDF, a Word file or a
/// picture of a page, taken out on this Mac by the system's own readers. Like any text read aloud, they go to the
/// voice only.
extension CompanionReading {
    enum DocumentKind: Equatable, Sendable {
        case pdf
        case word(NSAttributedString.DocumentType)
        /// A picture of a text: a photo of a page, a screenshot.
        case picture
        /// A Pages document: its own preview is read — the PDF inside when it was saved with one, else the picture of
        /// its first page. Its own format is Apple's and has no reader in the system.
        case pages
    }

    /// The documents read, by their extension; the biggest one opened; how many pages of a scan are recognized.
    nonisolated static let documentKinds: [String: DocumentKind] = [
        "pdf": .pdf, "docx": .word(.officeOpenXML), "doc": .word(.docFormat), "rtf": .word(.rtf), "odt": .word(.openDocument),
        "png": .picture, "jpg": .picture, "jpeg": .picture, "heic": .picture, "tiff": .picture, "tif": .picture,
        "pages": .pages,
    ]
    nonisolated static let largestDocument = 30_000_000
    nonisolated static let scanPages = 10
    /// A page or a picture is recognized at most this many pixels on its longer side.
    nonisolated static let scanSide: CGFloat = 2400

    /// A document by its name and size, without opening it.
    nonisolated static func isDocument(_ url: URL) -> Bool {
        guard let kind = documentKinds[url.pathExtension.lowercased()],
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey, .fileSizeKey]) else { return false }
        // A Pages document is one file (an archive) or, kept the old way, a folder shown as one.
        if kind == .pages, values.isPackage == true { return true }
        guard values.isRegularFile == true, let size = values.fileSize else { return false }
        return size > 0 && size <= largestDocument
    }

    /// The previews a Pages document carries, the fullest first.
    nonisolated static let pagesPreviews = ["QuickLook/Preview.pdf", "preview.jpg", "QuickLook/Thumbnail.jpg"]

    /// One of a Pages document's own previews as a file to read; the caller removes `folder` afterwards.
    nonisolated static func pagesPreview(of url: URL, into folder: URL) -> URL? {
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        for name in pagesPreviews {
            if isFolder {
                let inside = url.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: inside.path) { return inside }
                continue
            }
            // The archive's one named entry, by the system's own tool; nothing else is unpacked.
            // Read through a pipe and cut at `largestDocument`: a packed entry can unpack to far more than the disk has.
            let out = folder.appendingPathComponent((name as NSString).lastPathComponent)
            let unzip = Process()
            let pipe = Pipe()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzip.arguments = ["-p", url.path, name]
            unzip.standardOutput = pipe
            unzip.standardError = FileHandle.nullDevice
            guard (try? unzip.run()) != nil else { return nil }
            var data = Data()
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                data.append(chunk)
                if data.count > largestDocument { unzip.terminate(); break }
            }
            unzip.waitUntilExit()
            if unzip.terminationStatus == 0, !data.isEmpty, data.count <= largestDocument, (try? data.write(to: out)) != nil { return out }
            try? FileManager.default.removeItem(at: out)
        }
        return nil
    }

    /// Whether «Прочитать вслух» is offered for the file: a document by its name, a text file by its content.
    nonisolated static func readable(_ url: URL) -> Bool { isDocument(url) || text(of: url) != nil }

    /// The document's words, as far as it is read at once; nil — locked, nothing to read in it, not such a file.
    nonisolated static func document(_ url: URL) -> String? {
        guard isDocument(url), let kind = documentKinds[url.pathExtension.lowercased()] else { return nil }
        var text = ""
        switch kind {
        case .word(let type):
            // Never by guessing the type: an HTML reader would load what the file points at.
            text = (try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil))?.string ?? ""
        case .pdf:
            guard let pdf = PDFDocument(url: url), !pdf.isLocked else { return nil }
            // Page by page, only as far as it reads: a book is not taken out whole.
            for index in 0..<pdf.pageCount where text.count <= longest {
                if let page = pdf.page(at: index)?.string, !page.isEmpty { text += page + "\n" }
            }
            // A scan has pictures of pages and no text: its first pages are recognized on this Mac.
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for index in 0..<min(pdf.pageCount, scanPages) where text.count <= longest {
                    guard let page = pdf.page(at: index) else { continue }
                    let box = page.bounds(for: .mediaBox).size
                    let scale = scanSide / max(box.width, box.height, 1)
                    let image = page.thumbnail(of: CGSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
                    if let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { text += recognized(picture) + "\n" }
                }
            }
        case .pages:
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aihubbar-pages-" + UUID().uuidString)
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
            defer { try? FileManager.default.removeItem(at: folder) }
            guard let preview = pagesPreview(of: url, into: folder) else { return nil }
            return document(preview)
        case .picture:
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: scanSide] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
            text = recognized(picture)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// The text in a picture, a line a line, by the system's recognition; nothing leaves the Mac.
    nonisolated static func recognized(_ picture: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        guard (try? VNImageRequestHandler(cgImage: picture).perform([request])) != nil else { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
