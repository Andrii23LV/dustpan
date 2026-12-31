import Foundation

/// How a type of file is shown. Only the extension decides, so an unknown one never reaches the system.
enum FileType: Hashable {
    /// - Parameter limit: a bigger file would cost the system too much memory.
    case system(limit: Int64)
    /// - Parameter isWeb: Quick Look would load what it links to, or ask for the contacts and the calendar.
    case text(isWeb: Bool)
    case link
    case archive
    case other

    init(_ name: String) {
        let type = (name as NSString).pathExtension.lowercased()
        self =
            if Self.images.contains(type) {
                .system(limit: 200 << 20)
            } else if type == "pdf" {
                .system(limit: 500 << 20)
            } else if Self.media.contains(type) {
                .system(limit: .max)
            } else if Self.documents.contains(type) {
                .system(limit: 100 << 20)
            } else if Self.web.contains(type) {
                .text(isWeb: true)
            } else if Self.texts.contains(type) {
                .text(isWeb: false)
            } else if ["webloc", "inetloc", "url"].contains(type) {
                .link
            } else if ["zip", "tar", "tgz", "gz", "bz2", "xz", "7z"].contains(type) {
                .archive
            } else {
                .other
            }
    }

    static func isDocument(_ name: String) -> Bool {
        documents.contains((name as NSString).pathExtension.lowercased())
    }

    /// A zip archive, the older format of Office, or RTF. The system shows anything else in a web view.
    static func hasDocumentFormat(_ start: Data) -> Bool {
        [Data("PK\u{3}\u{4}".utf8), Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]), Data("{\\rtf".utf8)]
            .contains { start.starts(with: $0) }
    }

    static let images: Set = ["jpg", "jpeg", "png", "heic", "gif", "tiff", "tif", "webp", "bmp"]
    static let media: Set = ["mov", "mp4", "m4v", "mp3", "m4a", "wav", "aiff", "aif"]
    static let documents: Set = [
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf",
    ]
    static let web: Set = ["html", "htm", "shtml", "xhtml", "svg", "webarchive", "ics", "vcf"]
    static let texts: Set = [
        "txt", "text", "md", "markdown", "log", "csv", "tsv", "json", "jsonl", "xml", "yaml", "yml", "toml", "ini",
        "cfg", "conf", "plist", "diff", "patch", "tex", "srt", "vtt", "sql", "graphql", "proto", "swift", "h", "m",
        "mm", "c", "cc", "cpp", "hpp", "cs", "java", "kt", "kts", "gradle", "go", "rs", "rb", "py", "php", "pl", "lua",
        "r", "sh", "bash", "zsh", "fish", "command", "js", "mjs", "cjs", "jsx", "ts", "tsx", "vue", "svelte", "astro",
        "css", "scss", "sass", "less", "liquid", "tf", "ipynb",
    ]
}
