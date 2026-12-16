import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A self-contained, printable view of a journal. The restorable backup has its own format.
enum JournalAlbum {
    static func render(name: String, pages: [MemoryPage], voice: MemoryPage.Voice, picture: (String) throws -> Data) throws -> Data {
        var document = Data("""
        <!doctype html>
        <html lang="en"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <title>\(escape(name))</title>
        <style>
        body { margin: 0 auto; max-width: 46rem; padding: 2rem 1rem; color: #24211c; background: #faf6ea; font: 1.1rem Georgia, serif }
        h1, h2 { overflow-wrap: anywhere }
        .cover { padding: clamp(2rem, 10vw, 6rem) 0; border-top: 3px solid #8a9d8b }
        .cover h1 { font-size: clamp(2.5rem, 10vw, 5rem); line-height: 1.04; font-weight: normal; margin: .25em 0 }
        .cover p, time { color: #504c40 }
        article { border-top: 1px solid #c8c0af; padding: 1.5rem 0 }
        p { white-space: pre-wrap; overflow-wrap: anywhere; line-height: 1.55 }
        figure { margin: 0 }
        img { display: block; max-width: 100%; max-height: 38rem; object-fit: contain; margin: 1rem auto }
        a { color: #23546a }
        @media print {
            @page { margin: 18mm }
            body { max-width: none; padding: 0; background: white; color: black }
            .cover { break-after: page }
            article + article { break-before: page }
            article header, figure { break-inside: avoid }
            img { max-height: 140mm }
            figure a { display: none }
        }
        </style>
        <main><header class="cover"><h1>\(escape(name))</h1>\(coverDates(pages))</header>
        """.utf8)
        for page in pages {
            try Task.checkCancellation()
            let date = page.date.formatted(date: .long, time: .shortened)
            document.append(contentsOf: "<article><header><time datetime=\"\(page.date.ISO8601Format())\">\(page.happenedAt == nil ? "Saved " : "")\(escape(date))</time>".utf8)
            if let place = page.place { document.append(contentsOf: "<p>\(escape(place))</p>".utf8) }
            if !page.title.isEmpty { document.append(contentsOf: "<h2>\(escape(page.title))</h2>".utf8) }
            if !page.allowsRecall { document.append(contentsOf: "<small>Just for me</small>".utf8) }
            document.append(contentsOf: "</header>".utf8)
            for (index, key) in page.pictures.enumerated() {
                try Task.checkCancellation()
                let bytes = try picture(key)
                try appendPicture(bytes, number: index + 1, to: &document)
            }
            if voice == .all, let card = page.keptCardText { appendWords(card, by: "Kept card", to: &document) }
            if voice != .agent { appendWords(page.playerText, by: "Me", to: &document) }
            if voice != .player { appendWords(page.agentNote, by: page.agentName ?? "Sprout", to: &document) }
            if voice != .agent { appendWords(page.correction ?? "", by: "My correction", to: &document) }
            document.append(contentsOf: "</article>".utf8)
        }
        document.append(contentsOf: "</main></html>".utf8)
        return document
    }

    private static func coverDates(_ pages: [MemoryPage]) -> String {
        let dates = pages.map(\.date)
        guard let first = dates.min(), let last = dates.max() else { return "" }
        let start = first.formatted(date: .long, time: .omitted)
        let end = last.formatted(date: .long, time: .omitted)
        return "<p>" + escape(start == end ? start : "\(start) – \(end)") + "</p>"
    }

    private static func appendWords(_ words: String, by author: String, to document: inout Data) {
        guard !words.isEmpty else { return }
        document.append(contentsOf: "<p><strong>\(escape(author))</strong><br>\(escape(words))</p>".utf8)
    }

    private static func appendPicture(_ bytes: Data, number: Int, to document: inout Data) throws {
        document.append(contentsOf: "<figure>".utf8)
        let type = CGImageSourceCreateWithData(bytes as CFData, nil).flatMap(CGImageSourceGetType)
            .flatMap { UTType($0 as String) }
        let webTypes = [UTType.jpeg, .png, .gif]
        if let type, webTypes.contains(type), let mime = type.preferredMIMEType {
            document.append(contentsOf: "<img alt=\"Picture \(number)\" src=\"data:\(mime);base64,".utf8)
            document.append(bytes.base64EncodedData())
            document.append(contentsOf: "\">".utf8)
        } else {
            let image = try MemoryBook.preview(bytes, pixels: 1200)
            let preview = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(preview as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw MemoryBook.Problem.unreadableImage }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else { throw MemoryBook.Problem.unreadableImage }
            document.append(contentsOf: "<img alt=\"Picture \(number)\" src=\"data:image/jpeg;base64,".utf8)
            document.append((preview as Data).base64EncodedData())
            let suffix = type?.preferredFilenameExtension?.filter { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? ""
            let filename = "picture-\(number)" + (suffix.isEmpty ? "" : "." + suffix)
            document.append(contentsOf: "\"><a download=\"\(filename)\" href=\"data:application/octet-stream;base64,".utf8)
            document.append(bytes.base64EncodedData())
            document.append(contentsOf: "\">Save original picture \(number)</a>".utf8)
        }
        document.append(contentsOf: "</figure>".utf8)
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
