import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A self-contained, printable view of a journal. The restorable backup has its own format.
enum JournalAlbum {
    static func render(name: String, pages: [MemoryPage], voice: MemoryPage.Voice,
                       presentationLocale: Locale? = nil,
                       openingWords: String = "", sourceLabels: [String?]? = nil,
                       picture: (Int, String) throws -> Data, write: (Data) throws -> Void) throws {
        let copy = Presentation(locale: presentationLocale)
        func append(_ text: String) throws { try write(Data(text.utf8)) }
        try append("""
        <!doctype html>
        <html lang="\(escapeAttribute(copy.language))"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <meta name="referrer" content="no-referrer">
        <title>\(escape(name))</title><style>\(style)</style></head><body>
        <main><header class="cover"><div class="planet" aria-hidden="true"></div>
        <h1>\(escape(name))</h1><p class="dates">\(coverDates(pages, copy: copy))</p>
        """)
        if !openingWords.isEmpty { try append("<p class=\"opening\">\(escape(openingWords))</p>") }
        try append("</header>")
        if pages.count > 3 {
            let contents = copy.text("Contents")
            try append("<nav class=\"contents\" aria-label=\"\(escapeAttribute(contents))\"><h2>\(escape(contents))</h2><ol>")
            for (index, page) in pages.enumerated() {
                let label = page.title.isEmpty ? page.place ?? copy.text("A page") : page.title
                try append("<li><a href=\"#page-\(index + 1)\">\(escape(label))</a>\(time(page, copy: copy))</li>")
            }
            try append("</ol></nav>")
        }
        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            let date = time(page, copy: copy)
            let when = page.happenedAt == nil ? copy.text("Saved \(date)") : date
            try append("<article id=\"page-\(index + 1)\"><header><p class=\"when\">\(when)</p>")
            if let sourceLabels, let label = sourceLabels[index] {
                try append("<p class=\"when\">\(escape(label))</p>")
            }
            if let idea = page.idea {
                let label = copy.text(idea == .done ? "Idea · Done" : "Idea")
                try append("<span class=\"idea\">\(escape(label))</span>")
            }
            if let place = page.place { try append("<p class=\"place\">\(escape(place))</p>") }
            if !page.title.isEmpty { try append("<h2>\(escape(page.title))</h2>") }
            if !page.allowsRecall { try append("<span class=\"just-for-me\">\(escape(copy.text("Just for me")))</span>") }
            try append("</header>")
            for (number, key) in page.pictures.enumerated() {
                try Task.checkCancellation()
                try autoreleasepool {
                    let bytes = try picture(index, key)
                    try appendPicture(bytes, number: number + 1, copy: copy, write: write)
                }
            }
            if voice == .all, let card = page.keptCardText { try appendWords(card, by: copy.text("Kept card"), append: append) }
            if voice != .agent { try appendWords(page.playerText, by: copy.text("Me"), append: append) }
            if voice != .player {
                let author = page.agentName.map { copy.text("Assistant’s note · \($0)") } ?? copy.text("Assistant’s note")
                try appendWords(page.agentNote, by: author, kind: "assistant", append: append)
            }
            if voice != .agent {
                try appendWords(page.correction ?? "", by: copy.text("My correction"), kind: "correction", append: append)
            }
            try append("</article>")
        }
        // A book is often a gift, so its last words speak to whoever opens it. They only mention what is in this book.
        let created = copy.date(.now)
        let count = presentationLocale.map { pages.count.formatted(.number.locale($0)) } ?? String(pages.count)
        let origin = copy.text("From a Dear Little Planet journal about the game Petit Planet. Pages: \(count). Made \(created).")
        try append("<footer class=\"colophon\"><p>\(escape(origin))</p>")
        if voice != .player, pages.contains(where: { !$0.agentNote.isEmpty }) {
            try append("<p>\(escape(copy.text("Words marked as an assistant’s were written by an AI assistant. Everything else is by the person who keeps the journal.")))</p>")
        }
        try append("<p>\(escape(copy.text("This file opens in any browser, without an app, an account or the internet.")))</p>")
        try append("<p class=\"on-screen\">\(escape(copy.text("To print it on a phone, tap Share, then Print. On a computer, use the browser’s menu.")))</p>")
        try append("</footer></main></body></html>")
    }

    /// Only the on-screen and printed edition opts into the app language.
    private struct Presentation {
        let locale: Locale?

        var language: String { locale?.language.languageCode?.identifier ?? "en" }

        func text(_ key: String.LocalizationValue) -> String {
            let resource = LocalizedStringResource(key, locale: locale ?? Locale(identifier: "en"),
                                                   bundle: .atURL(Bundle.module.bundleURL))
            return String(localized: resource)
        }

        func date(_ date: Date) -> String {
            guard let locale else { return date.formatted(date: .long, time: .omitted) }
            return date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(locale))
        }
    }

    private static func time(_ page: MemoryPage, copy: Presentation) -> String {
        "<time datetime=\"\(page.date.ISO8601Format())\">\(escape(copy.date(page.date)))</time>"
    }

    private static func coverDates(_ pages: [MemoryPage], copy: Presentation) -> String {
        let dates = pages.map(\.date)
        guard let first = dates.min(), let last = dates.max() else { return "" }
        let start = escape(copy.date(first))
        let end = escape(copy.date(last))
        return start == end ? start : "\(start) – \(end)"
    }

    private static func appendWords(_ words: String, by author: String, kind: String = "",
                                    append: (String) throws -> Void) throws {
        guard !words.isEmpty else { return }
        try append("<section class=\"voice \(kind)\"><p class=\"who\">\(escape(author))</p>")
        try append("<p class=\"words\">\(escape(words))</p></section>")
    }

    /// Keep the encoded working set small even for a large original. Only the last chunk may carry padding.
    private static func writeBase64(_ bytes: Data, write: (Data) throws -> Void) throws {
        let chunk = 3 * 64 * 1024
        for start in stride(from: bytes.startIndex, to: bytes.endIndex, by: chunk) {
            try Task.checkCancellation()
            try autoreleasepool {
                let end = min(start + chunk, bytes.endIndex)
                try write(bytes[start..<end].base64EncodedData())
            }
        }
    }

    private static func appendPicture(_ bytes: Data, number: Int, copy: Presentation, write: (Data) throws -> Void) throws {
        func append(_ text: String) throws { try write(Data(text.utf8)) }
        try append("<figure>")
        let type = CGImageSourceCreateWithData(bytes as CFData, nil).flatMap(CGImageSourceGetType)
            .flatMap { UTType($0 as String) }
        let webTypes = [UTType.jpeg, .png, .gif]
        let alt = escapeAttribute(copy.text("Picture \(number)"))
        if let type, webTypes.contains(type), let mime = type.preferredMIMEType {
            try append("<img alt=\"\(alt)\" src=\"data:\(mime);base64,")
            try writeBase64(bytes, write: write)
            try append("\">")
        } else {
            let image = try MemoryBook.preview(bytes, pixels: 1200)
            let preview = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(preview as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw MemoryBook.Problem.unreadableImage }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else { throw MemoryBook.Problem.unreadableImage }
            try append("<img alt=\"\(alt)\" src=\"data:image/jpeg;base64,")
            try write((preview as Data).base64EncodedData())
            let suffix = type?.preferredFilenameExtension?.filter { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? ""
            let filename = "picture-\(number)" + (suffix.isEmpty ? "" : "." + suffix)
            try append("\"><a download=\"\(filename)\" href=\"data:application/octet-stream;base64,")
            try writeBase64(bytes, write: write)
            try append("\">\(escape(copy.text("Save original picture \(number)")))</a>")
        }
        try append("</figure>")
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeAttribute(_ value: String) -> String {
        escape(value).replacingOccurrences(of: "\"", with: "&quot;")
    }

    // The print and screen rules are shared with petit_mcp/book.py.
    private static let style = """
    :root { --paper: #fbf7ec; --ink: #27231d; --soft: #6c6558; --rule: #d8cfbb; --leaf: #4f6f57; --ember: #b5543a;
      --agent: #efe8d6; }
    * { box-sizing: border-box; }
    html { background: #ece5d3; }
    body { margin: 0 auto; max-width: 44rem; padding: clamp(1rem, 4vw, 2.5rem); color: var(--ink); background: var(--paper);
      font: 1.08rem/1.6 Georgia, "Iowan Old Style", "Palatino Linotype", serif; min-height: 100vh;
      box-shadow: 0 0 0 1px var(--rule), 0 1.5rem 3rem -2rem rgb(60 45 20 / .35); }
    h1, h2, h3 { font-weight: normal; overflow-wrap: anywhere; line-height: 1.15; }
    p { overflow-wrap: anywhere; }
    .cover { min-height: min(88vh, 46rem); display: flex; flex-direction: column; justify-content: center;
      padding: 3rem 0; text-align: center; }
    .planet { width: 4.5rem; height: 4.5rem; margin: 0 auto 2rem; border-radius: 50%; position: relative;
      background: radial-gradient(circle at 35% 30%, #f3dfa2, #c9a25a 55%, #8d6b38); }
    .planet::after { content: ""; position: absolute; inset: 42% -38%; border: 2px solid var(--leaf); border-radius: 50%;
      transform: rotate(-14deg); }
    .cover h1 { font-size: clamp(2.4rem, 9vw, 4.25rem); margin: 0 0 .75rem; letter-spacing: -.01em; }
    .cover .dates { color: var(--soft); letter-spacing: .08em; text-transform: uppercase; font-size: .85rem; margin: 0; }
    .opening { margin: 2.5rem auto 0; max-width: 32rem; font-size: 1.15rem; font-style: italic; white-space: pre-wrap; }
    .from-assistant { margin: 2rem auto 0; max-width: 32rem; text-align: start; }
    .contents { border-top: 1px solid var(--rule); padding: 1.5rem 0; }
    .contents h2 { font-size: .85rem; letter-spacing: .1em; text-transform: uppercase; color: var(--soft); margin: 0 0 .75rem; }
    .contents ol { margin: 0; padding: 0; list-style: none; }
    .contents li { display: flex; gap: 1rem; justify-content: space-between; padding: .2rem 0; border-bottom: 1px dotted var(--rule); }
    .contents a { color: inherit; text-decoration: none; }
    .contents time { color: var(--soft); white-space: nowrap; font-size: .9rem; }
    article { border-top: 1px solid var(--rule); padding: 2.25rem 0 1.5rem; }
    article header { margin-bottom: 1rem; }
    .when { color: var(--soft); font-size: .85rem; letter-spacing: .06em; text-transform: uppercase; margin: 0; }
    .place { color: var(--leaf); margin: .15rem 0 0; font-style: italic; }
    article h2 { font-size: 1.7rem; margin: .4rem 0 0; }
    .just-for-me { display: inline-block; margin-top: .4rem; font-size: .8rem; color: var(--ember); }
    .idea { display: inline-block; margin-top: .4rem; padding: .1rem .5rem; border: 1px solid var(--leaf); border-radius: 999px;
      color: var(--leaf); font: .78rem/1.5 system-ui, -apple-system, "Segoe UI", sans-serif; }
    figure { margin: 1.25rem 0; }
    img { display: block; max-width: 100%; max-height: 36rem; margin: 0 auto; object-fit: contain; border-radius: .2rem;
      box-shadow: 0 .6rem 1.4rem -1rem rgb(40 30 10 / .6); }
    .voice { margin: 1.1rem 0; }
    .voice .who { margin: 0 0 .2rem; font-size: .78rem; letter-spacing: .1em; text-transform: uppercase; color: var(--soft); }
    .voice .words { margin: 0; white-space: pre-wrap; }
    .voice.assistant { background: var(--agent); border-inline-start: 3px solid var(--leaf); padding: .7rem 1rem;
      border-radius: 0 .4rem .4rem 0; }
    .voice.assistant .words { font-family: system-ui, -apple-system, "Segoe UI", sans-serif; font-size: .95rem; }
    .voice.correction { border-inline-start: 3px solid var(--ember); padding-inline-start: 1rem; }
    .colophon { border-top: 1px solid var(--rule); margin-top: 2rem; padding-top: 1.25rem; color: var(--soft); font-size: .85rem; }
    .colophon p { margin: .3rem 0; }
    @media print {
      @page { margin: 18mm 16mm; }
      html, body { background: white; box-shadow: none; }
      body { max-width: none; padding: 0; color: black; }
      .cover { min-height: 0; padding: 30vh 0 0; break-after: page; }
      .contents { break-after: page; }
      article { break-before: page; border-top: 0; padding-top: 0; }
      article header, figure, .voice { break-inside: avoid; }
      img { max-height: 150mm; box-shadow: none; }
      .voice.assistant { background: none; border-inline-start-width: 2px; }
      .colophon { break-before: page; }
      .on-screen { display: none; }
    }
    """
}
