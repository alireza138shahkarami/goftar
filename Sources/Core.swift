import SwiftUI

@main struct GoftarApp: App {
    @State private var store = Store()
    var body: some Scene {
        WindowGroup {
            MainView().environment(store)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "fa_IR"))
                .tint(.teal)
        }
    }
}

enum NoteKind: String, Codable, CaseIterable, Identifiable {
    case general = "یادداشت", definition = "تعریف", key = "نکته مهم", example = "مثال",
         theorist = "نظریه‌پرداز", link = "ارتباط با موضوع قبلی", question = "سؤال", critique = "نقد شخصی"
    var id: Self { self }
    var pattern: String {
        switch self {
        case .general: "یادداشت عادی"
        case .key: "نکته[\\s\u{200C}]*(?:ی )?مهم"
        case .theorist: "نظریه[\\s\u{200C}]*پرداز"
        case .link: "ارتباط با موضوع قبلی?"
        case .question: "(?:سؤال|سوال|سئوال)"
        case .critique: "نقد شخصی"
        default: rawValue
        }
    }
}

/// Splits speech at spoken labels. A nil category means "keep the current one".
func parse(_ text: String) -> [(NoteKind?, String)] {
    let ns = text as NSString
    var hits: [(NSRange, NoteKind)] = []
    for c in NoteKind.allCases {
        // One-word labels need punctuation or a pause, so ordinary sentences are not split.
        var p = "(?:^|(?<=[.!؟?\\n]))\\s*\(c.pattern)\\s*(?:[:،,.؛]|$)"
        if c.rawValue.contains(" ") { p += "|^\\s*\(c.pattern)(?=\\s)" }
        let re = try! NSRegularExpression(pattern: p)
        re.matches(in: text, range: NSRange(location: 0, length: ns.length)).forEach { hits.append(($0.range, c)) }
    }
    hits.sort { $0.0.location < $1.0.location }
    var out: [(NoteKind?, String)] = []
    var start = 0
    var current: NoteKind? = nil
    for (r, c) in hits where r.location >= start {
        let before = ns.substring(with: NSRange(location: start, length: r.location - start)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !before.isEmpty { out.append((current, before)) }
        current = c
        start = NSMaxRange(r)
    }
    out.append((current, ns.substring(from: start).trimmingCharacters(in: .whitespacesAndNewlines)))
    return out
}

func tidyPersian(_ s: String) -> String {
    s.replacingOccurrences(of: "ي", with: "ی").replacingOccurrences(of: "ك", with: "ک")
     .replacingOccurrences(of: "(?<!\\S)(ن?می) (?=\\S)", with: "$1\u{200C}", options: .regularExpression)
     .replacingOccurrences(of: " (ها|های|هایی)(?![\\p{L}])", with: "\u{200C}$1", options: .regularExpression)
}

struct Note: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var updated = Date()
    var book, chapter, page, topic: String
    var category: NoteKind
    var text: String
}

@Observable final class Store {
    var notes: [Note] = [] { didSet { save() } }
    var book = UserDefaults.standard.string(forKey: "book") ?? "دفتر من" { didSet { UserDefaults.standard.set(book, forKey: "book") } }
    var chapter = ""
    var page = ""
    var topic = ""    
    var category = NoteKind.general
    var error: String?
    private var canSave = true
    private let file = URL.documentsDirectory.appending(path: "notes.json")

    init() {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do { notes = try JSONDecoder().decode([Note].self, from: Data(contentsOf: file)) }
        catch { canSave = false; self.error = "خواندن یادداشت‌ها ناموفق بود؛ برای حفظ فایل، ذخیره غیرفعال شد." }
    }
    private func save() {
        guard canSave else { return }
        do { try JSONEncoder().encode(notes).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        catch { self.error = "ذخیره ناموفق بود: \(error.localizedDescription)" }
    }
    var books: [String] { Array(Set(notes.map(\.book) + [book])).sorted() }

    func add(_ raw: String) {
        for (spoken, text) in parse(tidyPersian(raw)) {
            if let spoken { category = spoken }
            if text.isEmpty { continue }
            // A short pause continues the paragraph; a longer one starts a new note.
            if let i = notes.indices.last, notes[i].book == book, notes[i].chapter == chapter, notes[i].page == page,
               notes[i].topic == topic, notes[i].category == category, Date().timeIntervalSince(notes[i].updated) < 12 {
                notes[i].text += " " + text
                notes[i].updated = Date()
            } else {
                notes.append(Note(book: book, chapter: chapter, page: page, topic: topic, category: category, text: text))
            }
        }
    }

    func export(_ ext: String) throws -> URL {
        let md = ext == "md"
        var s = (md ? "# " : "") + book + "\n"
        let mine = notes.filter { $0.book == book }
        var chapters: [String] = []
        for n in mine where !chapters.contains(n.chapter) { chapters.append(n.chapter) }
        for ch in chapters {
            s += "\n" + (md ? "## " : "") + (ch.isEmpty ? "بدون فصل" : "فصل \(ch)") + "\n"
            for c in NoteKind.allCases {
                let group = mine.filter { $0.chapter == ch && $0.category == c }
                if group.isEmpty { continue }
                s += "\n" + (md ? "### " : "") + c.rawValue + "\n"
                for n in group {
                    let meta = [n.topic, n.page.isEmpty ? "" : "ص \(n.page)", n.date.formatted(.dateTime.locale(Locale(identifier: "fa_IR")))]
                        .filter { !$0.isEmpty }.joined(separator: "، ")
                    s += "\n\(n.text)\n(\(meta))\n"
                }
            }
        }
        let url = URL.temporaryDirectory.appending(path: "notes.\(ext)")
        if ext == "pdf" { try pdf(s).write(to: url) } else { try s.write(to: url, atomically: true, encoding: .utf8) }
        return url
    }

    private func pdf(_ s: String) -> Data {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = .rightToLeft
        style.alignment = .right
        style.lineSpacing = 5
        let text = NSAttributedString(string: s, attributes: [.font: UIFont.systemFont(ofSize: 13), .paragraphStyle: style])
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(UISimpleTextPrintFormatter(attributedText: text), startingAtPageAt: 0)
        let paper = CGRect(x: 0, y: 0, width: 595, height: 842)
        renderer.setValue(paper, forKey: "paperRect")
        renderer.setValue(paper.insetBy(dx: 40, dy: 48), forKey: "printableRect")
        return UIGraphicsPDFRenderer(bounds: paper).pdfData { ctx in
            for i in 0..<renderer.numberOfPages { ctx.beginPage(); renderer.drawPage(at: i, in: paper) }
        }
    }
}
