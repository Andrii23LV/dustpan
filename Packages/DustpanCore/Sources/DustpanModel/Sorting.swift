import Foundation

/// Folders by type for the files in Downloads (spec, 5.8).
public enum FileCategory: CaseIterable, Sendable {
    case images, documents, spreadsheets, archives, installers, audio, video, code, data, diagrams

    public enum Fallback: Sendable {
        case create
        case use(FileCategory)
        case leaveFile
    }

    public var ukrainianName: String {
        switch self {
        case .images: "Зображення"
        case .documents: "Документи"
        case .spreadsheets: "Таблиці"
        case .archives: "Архіви"
        case .installers: "Інсталятори"
        case .audio: "Аудіо"
        case .video: "Відео"
        case .code: "Код"
        case .data: "Дані"
        case .diagrams: "Діаграми"
        }
    }

    public var englishName: String { "\(self)" }

    var extensions: Set<String> {
        switch self {
        case .images: ["png", "jpg", "jpeg", "heic", "gif", "webp", "svg", "tiff", "avif", "psd"]
        case .documents:
            ["pdf", "doc", "docx", "pages", "txt", "rtf", "md", "odt", "epub", "ppt", "pptx", "key"]
        case .spreadsheets: ["xls", "xlsx", "numbers", "csv", "tsv", "ods"]
        case .archives: ["zip", "gz", "tgz", "tar", "bz2", "xz", "7z", "rar"]
        case .installers: ["dmg", "pkg"]
        case .audio: ["mp3", "m4a", "wav", "flac", "aac"]
        case .video: ["mp4", "mov", "mkv", "webm", "avi"]
        case .code: ["js", "ts", "jsx", "tsx", "py", "swift", "sh", "html", "css", "sql", "ipynb"]
        case .data: ["json", "ndjson", "xml", "yaml", "yml", "parquet", "log"]
        case .diagrams: ["drawio", "excalidraw", "mmd", "puml", "fig"]
        }
    }

    /// What to do when there is no folder with either name.
    public var fallback: Fallback {
        switch self {
        case .spreadsheets: .use(.documents)
        case .code, .data, .diagrams: .leaveFile
        default: .create
        }
    }

    public init?(fileName: String) {
        let type = (fileName as NSString).pathExtension.lowercased()
        guard let category = Self.allCases.first(where: { $0.extensions.contains(type) }) else { return nil }
        self = category
    }

    /// - Parameter folderName: in Ukrainian or English, in any letter case.
    public init?(folderName: String) {
        let name = folderName.precomposedStringWithCanonicalMapping.lowercased()
        let found = Self.allCases.first { [$0.englishName, $0.ukrainianName.lowercased()].contains(name) }
        guard let found else { return nil }
        self = found
    }
}

/// A rule of the user. All conditions have to match (FR-323).
public struct SortRule: Identifiable, Hashable, Codable, Sendable {
    public enum Condition: Hashable, Codable, Sendable {
        case nameContains(String)
        /// One or more: "m4a, mp3".
        case fileExtension(String)
        case olderThan(days: Int)
        /// The address the browser got the file from.
        case downloadedFrom(String)
    }

    public var id: UUID
    public var name: String
    public var conditions: [Condition]
    public var folder: String
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String, conditions: [Condition], folder: String, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.conditions = conditions
        self.folder = folder
        self.isEnabled = isEnabled
    }

    /// - Parameter sources: asked only when a condition needs them.
    public func matches(name: String, added: Date?, sources: () -> [String], now: Date) -> Bool {
        isEnabled && !conditions.isEmpty
            && conditions.allSatisfy { condition in
                switch condition {
                case .nameContains(let text): return name.contains(ignoringCase: text)
                case .fileExtension(let text):
                    let types = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                    return types.contains((name as NSString).pathExtension.lowercased())
                case .olderThan(let days): return Age.days(since: added, now: now).map { $0 >= days } ?? false
                case .downloadedFrom(let text): return sources().contains { $0.contains(ignoringCase: text) }
                }
            }
    }
}

extension String {
    /// An empty text is a condition nobody has filled in, so it matches nothing.
    fileprivate func contains(ignoringCase text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        return !text.isEmpty && range(of: text, options: .caseInsensitive) != nil
    }
}

/// One line of the plan: which file goes where (FR-326).
public struct SortMove: Identifiable, Hashable, Sendable {
    public var id: String { item.path }
    /// Its reason says why.
    public var item: Item
    public var folder: String
    /// Another one than now when the name is taken there (FR-327).
    public var name: String

    public init(item: Item, folder: String, name: String) {
        self.item = item
        self.folder = folder
        self.name = name
    }
}
