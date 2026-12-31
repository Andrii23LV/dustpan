import DustpanModel
import Foundation
import Synchronization
import Testing

@testable import DustpanPreview
@testable import DustpanSystem

/// A temporary folder with files made for one test.
final class Folder: Sendable {
    let path: String

    init() throws {
        let url = URL.temporaryDirectory.appending(path: "dustpan-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        path = url.path
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    func file(_ name: String, _ content: Data) throws -> FilePreview {
        let file = path + "/" + name
        try content.write(to: URL(filePath: file))
        return FilePreview(path: file, identity: try FileStatus(path: file).identity)
    }

    func file(_ name: String, _ text: String = "text") throws -> FilePreview { try file(name, Data(text.utf8)) }
}

private let mark = "SECRET-CONTENT"

@Test(arguments: [
    ".env", ".env.local", ".ENV.Production", ".netrc", ".npmrc", ".pypirc", ".pgpass", ".htpasswd", "id_rsa",
    "id_rsa.pub", "id_dsa", "id_ecdsa_work", "id_ed25519", "credentials", "credentials.csv", "Credentials.json",
    "secrets.yml", "client_secret_123.json", "my-service-account-1.json", "a.pem", "a.key", "a.p8", "a.p12", "a.pfx",
    "a.CER", "a.crt", "a.der", "a.jks", "a.keystore", "a.ppk", "a.kdbx", "a.ovpn", "a.asc", "a.gpg",
    // The secret wins over the type.
    "secrets.html", "credentials.pdf", ".env.zip",
])
func `PRV-SAFE-004 secret file shows nothing until the user agrees`(name: String) async throws {
    let folder = try Folder()
    let file = try folder.file(name, mark)
    #expect(await file.preview(isRevealed: false) == .secret(variables: []))
    #expect(await file.preview(isRevealed: true) == .text(mark, isCut: false, isWeb: false))
}

@Test(arguments: ["RSA PRIVATE KEY", "PRIVATE KEY", "OPENSSH PRIVATE KEY", "PGP PRIVATE KEY BLOCK"])
func `PRV-SAFE-004 text with a private key is a secret`(header: String) async throws {
    let text = "notes\n-----BEGIN \(header)-----\n\(mark)"
    let folder = try Folder()
    for name in ["notes.txt", "page.html"] {
        let file = try folder.file(name, text)
        #expect(await file.preview(isRevealed: false) == .secret(variables: []))
        #expect(await file.preview(isRevealed: true) == .text(text, isCut: false, isWeb: name == "page.html"))
    }
    let wide = try folder.file("wide.txt", try #require(text.data(using: .utf16)))
    #expect(await wide.preview(isRevealed: false) == .secret(variables: []))
}

@Test func `PRV-SAFE-004 Keynote presentation is not a key`() async throws {
    let folder = try Folder()
    #expect(await (try folder.file("Talk.key", "PK\u{3}\u{4}")).preview(isRevealed: false) == .quickLook)
    #expect(await (try folder.file("license.key", "PKA1B2C3")).preview(isRevealed: false) == .secret(variables: []))
    #expect(await (try folder.file("secrets.key", "PK\u{3}\u{4}")).preview(isRevealed: false) == .secret(variables: []))
}

@Test func `PRV-SAFE-004 a copy of a secret is a secret under any name`() async throws {
    let folder = try Folder()
    let file = try folder.file("config.json", mark)
    #expect(await file.preview(isRevealed: false) == .text(mark, isCut: false, isWeb: false))
    let copy = FilePreview(path: file.path, identity: file.identity, copies: ["a.json", "client_secret_1.json"])
    #expect(await copy.preview(isRevealed: false) == .secret(variables: []))
    #expect(await copy.preview(isRevealed: true) == .text(mark, isCut: false, isWeb: false))
}

@Test(arguments: ["report.pdf", "monkey.txt", "environment.txt", "a.certificate", "accredentials.txt"])
func `PRV-SAFE-004 ordinary file is not a secret`(name: String) {
    #expect(!SecretFile.hidesContent(name))
}

@Test(arguments: [
    ("A=\(mark)\nexport B = '\(mark)'\r\n# C=\(mark)\n\nD=", ["A", "B", "D"]),
    ("KEY=\"-----BEGIN\nHIDDEN=\(mark)\n-----END\"\nNEXT=1", ["KEY", "NEXT"]),
    ("KEY=\"a \\\" \nHIDDEN=1\"\nNEXT=1", ["KEY", "NEXT"]),
    // The value goes on without quotes, so nobody can tell where it ends.
    ("KEY=-----BEGIN PRIVATE KEY-----\nMIIEvQ\nHIDDEN=\(mark)", ["KEY"]),
    ("KEY=abc\nQWxhZGRpbg==\nNEXT=1", ["KEY"]),
    ("KEY=abc\\\nHIDDEN=1\nNEXT=1", ["KEY", "NEXT"]),
    ("KEY='no end\nHIDDEN=1", ["KEY"]),
    ("{\"a\": \"\(mark)\"}", []),
    ("KEY=abc\nc2VjcmV0dmFsdWU=\nNEXT=1", ["KEY"]),
    ("KEY=$'abc\nHIDDEN=1'\nNEXT=1", ["KEY"]),
    ("KEY=a#'b\nHIDDEN=1'", ["KEY"]),
    ("KEY=$(cat <<END\nHIDDEN=1\nEND\n)", ["KEY"]),
    ("KEY=\"a\"'\nHIDDEN=1'", ["KEY"]),
    ("KEY=\"a\" # it's a note\nNEXT=a # it's too\nLAST=1", ["KEY", "NEXT", "LAST"]),
    // Programs do not agree on whether this quote is the last one.
    ("DIR='C:\\data\\'\nB='first\nHIDDEN=1'", ["DIR"]),
    ("DIR='C:\\data\\'\nB=1\nC='\nHIDDEN=1", ["DIR"]),
])
func `PRV-SAFE-005 only the names of the variables are shown`(text: String, names: [String]) async throws {
    let folder = try Folder()
    #expect(await (try folder.file(".env", text)).preview(isRevealed: false) == .secret(variables: names))
}

@Test func `PRV-SAFE-003 file in iCloud is not opened`() async throws {
    let folder = try Folder()
    for name in ["a.pdf", "a.txt", ".env"] {
        var file = try folder.file(name)
        // Opening it would fail with "no access".
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(await file.preview(isRevealed: true) == .unavailable(.noAccess))
        file.isCloudOnly = { _ in true }
        #expect(await file.preview(isRevealed: true) == .unavailable(.cloudOnly))
    }
}

@Test func `PRV-SAFE-003 file that leaves for iCloud after the check is not shown`() async throws {
    let folder = try Folder()
    for name in ["a.pdf", "a.txt", "a.zip"] {
        var file = try folder.file(name)
        let checks = Mutex(0)
        file.isCloudOnly = { _ in
            checks.withLock {
                $0 += 1
                return $0 > 1
            }
        }
        #expect(await file.preview(isRevealed: false) == .unavailable(.cloudOnly))
    }
}

@Test func `PRV-SAFE-007 only the checked types go to the system`() async throws {
    let folder = try Folder()
    let system = [
        "jpg", "PNG", "heic", "gif", "tiff", "webp", "bmp", "pdf", "mov", "mp4", "m4v", "mp3", "m4a", "wav", "aiff",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "rtf",
    ]
    for type in system {
        let content = FileType.isDocument("a." + type) ? "PK\u{3}\u{4}" : "text"
        #expect(await (try folder.file("a." + type, content)).preview(isRevealed: false) == .quickLook, "\(type)")
    }
    for type in ["html", "HTM", "shtml", "xhtml", "svg", "webarchive", "ics", "vcf"] {
        let preview = await (try folder.file("a." + type)).preview(isRevealed: false)
        #expect(preview == .text("text", isCut: false, isWeb: true), "\(type)")
    }
    for type in ["txt", "md", "csv", "json", "log", "swift"] {
        let preview = await (try folder.file("a." + type)).preview(isRevealed: false)
        #expect(preview == .text("text", isCut: false, isWeb: false), "\(type)")
    }
    for type in ["zip", "tar", "tgz", "gz", "bz2", "xz", "7z"] {
        #expect(await (try folder.file("a." + type)).preview(isRevealed: false) == .archive, "\(type)")
    }
    for name in ["a.dmg", "a.pkg", "a.unknown", "a", "a.eml", "a.html.bak"] {
        #expect(await (try folder.file(name)).preview(isRevealed: false) == .unavailable(.noPreview), "\(name)")
    }
}

@Test func `PRV-SAFE-007 web page with the name of a document is text`() async throws {
    let folder = try Folder()
    let page = "<html><img src=\"http://example.com/a.png\"></html>"
    for name in ["a.doc", "a.docx", "a.XLS", "a.xlsx", "a.ppt", "a.pages", "a.rtf"] {
        let preview = await (try folder.file(name, page)).preview(isRevealed: false)
        #expect(preview == .text(page, isCut: false, isWeb: true), "\(name)")
        #expect(await (try folder.file(name, "")).preview(isRevealed: false) == .unavailable(.damaged), "\(name)")
        let junk = try folder.file(name, Data([1, 0, 2, 0xFF]))
        #expect(await junk.preview(isRevealed: false) == .unavailable(.damaged), "\(name)")
    }
    let old = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0])
    #expect(await (try folder.file("b.xls", old)).preview(isRevealed: false) == .quickLook)
    #expect(await (try folder.file("b.doc", "{\\rtf1 hello}")).preview(isRevealed: false) == .quickLook)
}

@Test func `PRV-SAFE-007 link shows its address`() async throws {
    let folder = try Folder()
    let address = "http://example.com/?a=1"
    for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
        let data = try PropertyListSerialization.data(fromPropertyList: ["URL": address], format: format, options: 0)
        for name in ["a.webloc", "a.inetloc"] {
            #expect(await (try folder.file(name, data)).preview(isRevealed: false) == .address(address))
        }
    }
    let shortcut = try folder.file("a.url", "[InternetShortcut]\r\nURL=\(address)\r\n")
    #expect(await shortcut.preview(isRevealed: false) == .address(address))
    #expect(await (try folder.file("b.webloc", "junk")).preview(isRevealed: false) == .unavailable(.damaged))
}

@Test func `PRV-SAFE-009 size limits`() async throws {
    let folder = try Folder()
    for (name, size, expected) in [
        ("a.jpg", 200 << 20, PreviewContent.quickLook), ("b.jpg", 200 << 20 + 1, .unavailable(.tooLarge)),
        ("a.pdf", 500 << 20 + 1, .unavailable(.tooLarge)), ("a.docx", 100 << 20 + 1, .unavailable(.tooLarge)),
        ("a.mov", 5 << 30, .quickLook), ("a.log", 5 << 30, .unavailable(.noPreview)),
        (".env", 5 << 30, .secret(variables: [])),
    ] {
        var file = try folder.file(name, "")
        // The file has a hole, so it takes no space.
        try #require(truncate(file.path, off_t(size)) == 0)
        file = FilePreview(path: file.path, identity: try FileStatus(path: file.path).identity)
        #expect(await file.preview(isRevealed: false) == expected, "\(name)")
    }
}

@Test func `PRV-SAFE-009 long text is cut between characters`() async throws {
    let folder = try Folder()
    // Two bytes each after the first one, so the limit goes through the middle of one.
    let text = "a" + String(repeating: "я", count: 1 << 19)
    let preview = await (try folder.file("a.txt", text)).preview(isRevealed: false)
    #expect(preview == .text(String(text.dropLast()), isCut: true, isWeb: false))
    // Mostly English text with a few other letters looks like an old encoding once it is cut.
    let start = String(repeating: "{\"id\": 12, \"name\": \"Олена\"}\n", count: 40_000).utf8.prefix(1 << 20 - 1)
    let mixed = String(decoding: start, as: UTF8.self)
    for last in ["я", "—", "😀"] {
        let file = try folder.file("b.json", mixed + last + "tail")
        #expect(await file.preview(isRevealed: false) == .text(mixed, isCut: true, isWeb: false), "\(last)")
    }
}

@Test func `PRV-SAFE-009 text in other encodings, empty and binary files`() async throws {
    let folder = try Folder()
    let text = "Привіт, це звичайний текст українською мовою.\nДругий рядок тексту."
    for encoding in [String.Encoding.utf16, .windowsCP1251] {
        let file = try folder.file("a.txt", try #require(text.data(using: encoding)))
        #expect(await file.preview(isRevealed: false) == .text(text, isCut: false, isWeb: false), "\(encoding)")
    }
    #expect(await (try folder.file("b.txt", "")).preview(isRevealed: false) == .text("", isCut: false, isWeb: false))
    let binary = try folder.file("c.txt", Data([1, 0, 2, 0xFF]))
    #expect(await binary.preview(isRevealed: false) == .unavailable(.noPreview))
}

@Test func `PRV-SAFE-010 changed or missing file is not shown`() async throws {
    let folder = try Folder()
    let changed = try folder.file("a.txt")
    _ = try folder.file("a.txt", "other text")
    #expect(await changed.preview(isRevealed: false) == .unavailable(.changed))
    // A new file offers no download: it is not the one from the list.
    var replaced = changed
    replaced.isCloudOnly = { _ in true }
    #expect(await replaced.preview(isRevealed: false) == .unavailable(.changed))
    let becameFolder = try folder.file("c.txt")
    try FileManager.default.removeItem(atPath: becameFolder.path)
    try FileManager.default.createDirectory(atPath: becameFolder.path, withIntermediateDirectories: false)
    #expect(await becameFolder.preview(isRevealed: false) == .unavailable(.changed))
    let missing = try folder.file("b.txt")
    try FileManager.default.removeItem(atPath: missing.path)
    #expect(await missing.preview(isRevealed: false) == .unavailable(.missing))
}

@Test func `PRV-SAFE-010 file replaced between the check and the reading`() async throws {
    let folder = try Folder()
    var file = try folder.file("a.txt")
    let status = try FileStatus(path: file.path)
    _ = try folder.file("a.txt", mark)
    file.status = { _ in status }
    #expect(await file.preview(isRevealed: false) == .unavailable(.changed))
}

@Test func `PRV-SAFE-012 symlink is not followed`() async throws {
    let folder = try Folder()
    let target = try folder.file("target.txt", mark)
    let link = folder.path + "/link.txt"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target.path)
    let file = FilePreview(path: link, identity: try FileStatus(path: link).identity)
    #expect(await file.preview(isRevealed: true) == .unavailable(.noPreview))
    // Even when the link appears after the check.
    let status = try FileStatus(path: target.path)
    var late = FilePreview(path: link, identity: target.identity)
    late.status = { _ in status }
    #expect(await late.preview(isRevealed: true) == .unavailable(.changed))
}

/// Everything about a file that a preview must not change. The access time is not here: any reading changes it.
struct Snapshot: Equatable {
    var content: Data
    var modifiedAt: Date
    var mode: Int
    var flags: UInt32
    var attributes: [String: Data] = [:]

    init(_ path: String) throws {
        var info = stat()
        try #require(lstat(path, &info) == 0)
        mode = Int(info.st_mode)
        flags = info.st_flags
        modifiedAt = try FileStatus(path: path).identity.modifiedAt
        content = try Data(contentsOf: URL(filePath: path))
        var names = [CChar](repeating: 0, count: 4096)
        let length = listxattr(path, &names, names.count, XATTR_NOFOLLOW)
        try #require(length >= 0)
        for name in names[..<length].split(separator: 0).map({ String(decoding: $0.map(UInt8.init), as: UTF8.self) }) {
            var value = Data(count: max(0, getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)))
            _ = value.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
            attributes[name] = value
        }
    }
}

/// macOS keeps the date for `kMDItemLastUsedDate` in this attribute of the file.
let lastUse = "com.apple.lastuseddate#PS"

@Test func `PRV-SAFE-001 PRV-SAFE-002 a hundred previews change no file`() async throws {
    let folder = try Folder()
    let types = [
        "jpg", "pdf", "mov", "docx", "html", "svg", "webloc", "zip", "txt", "json", "log", "ics", "pem", "key", "dmg",
        "unknown", "md", "csv", "env", "rtf",
    ]
    let contents = ["", "plain text", "PK\u{3}\u{4}", "A=1\nB=2", "-----BEGIN PRIVATE KEY-----"]
    var files: [FilePreview] = []
    for (index, content) in contents.enumerated() {
        for type in types {
            let file = try folder.file(type == "env" ? ".env.\(index)" : "\(index).\(type)", content)
            for name in [lastUse, "com.example.mark"] {
                try #require(setxattr(file.path, name, "0123456789abcdef", 16, 0, XATTR_NOFOLLOW) == 0)
            }
            files.append(file)
        }
    }
    #expect(files.count == 100)
    let before = try files.map { try Snapshot($0.path) }
    #expect(before.allSatisfy { $0.attributes[lastUse]?.count == 16 })
    for file in files {
        for isRevealed in [false, true] { _ = await file.preview(isRevealed: isRevealed) }
    }
    #expect(try files.map { try Snapshot($0.path) } == before)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 100)
}
