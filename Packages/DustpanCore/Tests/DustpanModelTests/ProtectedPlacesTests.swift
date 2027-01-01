import DustpanModel
import Foundation
import Testing

private let home = "/Users/me"
private let places = ProtectedPlaces(
    home: home,
    allowed: ["Library/Caches/Yarn", ".npm/_cacache"],
    exclusions: ["/Users/me/Work/keep"]
)

@Test(arguments: [
    "/System/x", "/Library/x", "/usr/local/x", "/private/etc/hosts", "/opt/homebrew", "/Volumes/Disk/x", "/", "",
    "relative/path", "/Users/other/x", "/Users/me", "/Users/me/.ssh", "/Users/me/.ssh/id_ed25519",
    "/Users/me/.aws/credentials", "/Users/me/.claude/x", "/Users/me/.unknown-future-tool", "/Users/me/.npm",
    "/Users/me/.Trash/x", "/Users/me/Library", "/Users/me/Library/Caches",
    "/Users/me/Library/Keychains/login.keychain-db",
    "/Users/me/Library/Mail/x", "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/a.txt",
    "/Users/me/Downloads", "/Users/me/Documents", "/Users/me/Pictures", "/Users/me/Music/Music/x",
    "/Users/me/Movies/TV", "/Users/me/Pictures/Photos Library.photoslibrary",
    "/Users/me/Pictures/Photos Library.photoslibrary/originals/a.heic", "/Applications",
    "/Applications/Utilities/X.app", "/Applications/A.app/Contents/B.app", "/Applications/Folder",
    "/Users/me/Library/Caches/com.example.app/deep", "/Users/me/Library/Caches/example.app",
    "/Users/me/Library/Caches/com.apple.Safari", "/Users/me/Library/Group Containers/com.example.app",
    "/Users/me/Library/Application Support/Tool", "/Users/me/Library/Cookies/com.example.app",
])
func `SAFE-005 protected place`(path: String) {
    #expect(places.contains(path))
}

@Test(arguments: [
    "/users/ME/.SSH/id", "/Users/me/LIBRARY/Keychains/x", "/Users/me/Downloads/../.ssh/id", "/Users/me/./.ssh",
])
func `SAFE-005 letter case and dots do not get around the rule`(path: String) {
    #expect(places.contains(path))
}

@Test func `SAFE-005 user exclusions protect everything inside and every folder around`() {
    #expect(places.contains("/Users/me/Work/keep"))
    #expect(places.contains("/Users/me/Work/keep/a/b"))
    #expect(places.contains("/Users/me/Work"))
    #expect(!places.contains("/Users/me/Work/keep-not"))
}

@Test func `SAFE-005 Unicode composition does not get around the rule`() {
    let places = ProtectedPlaces(home: home, exclusions: ["/Users/me/Work/Ki\u{0457}v"])
    #expect(places.contains("/Users/me/Work/Ki\u{0456}\u{0308}v/a"))
}

/// The disk takes these names for the same one.
@Test(arguments: [
    ("Straße", "STRASSE"), ("\u{FB01}les", "files"), ("De\u{17F}k", "desk"), ("ΑΣ", "ας"), ("\u{212A}ey", "key"),
])
func `SAFE-005 another spelling of the same name does not get around the rule`(name: String, other: String) {
    for (excluded, path) in [(name, other), (other, name)] {
        #expect(ProtectedPlaces(home: home, exclusions: [home + "/Work/" + excluded]).contains(home + "/Work/" + path))
    }
    #expect(ProtectedPlaces(home: home).contains(home + "/Mu\u{17F}ic/Mu\u{17F}ic/a"))
}

@Test func `SAFE-005 an exclusion works when it is written through the data volume`() {
    let places = ProtectedPlaces(home: home, exclusions: ["/System/Volumes/Data/Users/me/Documents/keep"])
    #expect(places.contains(home + "/Documents/keep/a") && !places.contains(home + "/Documents/other"))
    #expect(places.contains("/System/Volumes/Data/Users/me/Documents/other"))
}

@Test func `SPC-004 a private place is private through the data volume too`() {
    let places = ProtectedPlaces(home: home, exclusions: [home + "/Work/secret"])
    for path in ["/Library/Mail/V10", "/Library/Keychains", "/Work/secret/a"] {
        #expect(places.isPrivate(home + path) && places.isPrivate("/System/Volumes/Data" + home + path), "\(path)")
    }
    #expect(!places.isPrivate("/System/Volumes/Data" + home + "/Work") && !places.isPrivate("/System/Volumes/Data"))
}

@Test func `SAFE-005 nothing inside a git folder is touched`() {
    let places = ProtectedPlaces(home: home)
    for path in ["/Work/app/.git", "/Work/app/.git/hooks/pre-commit", "/Work/app/.Git/config"] {
        #expect(places.contains(home + path), "\(path)")
    }
    #expect(!places.contains(home + "/Work/app/.gitignore") && !places.contains(home + "/Work/app.git"))
}

@Test(arguments: [
    "/Users/me/Downloads/a.dmg", "/Users/me/Documents/Work/app/node_modules", "/Users/me/Library/Caches/Yarn/v6",
    "/Users/me/.npm/_cacache", "/Applications/Figma.app", "/Users/me/Applications/Tool.app",
    "/Applications/Folder/Figma.app", "/Users/me/Library/Preferences/com.example.app.plist",
    "/Users/me/Library/Containers/com.example.app",
])
func `SAFE-005 ordinary places are open`(path: String) {
    #expect(!places.contains(path))
}

@Test func `SAFE-005 the allowed list cannot open the strictest folders`() {
    let places = ProtectedPlaces(home: home, allowed: ["Library/Mail/x", "Library/Keychains"])
    #expect(places.contains("/Users/me/Library/Mail/x"))
    #expect(places.contains("/Users/me/Library/Keychains/a"))
}

@Test func `SAFE-005 iCloud Drive opens only with the setting`() {
    let places = ProtectedPlaces(home: home, includesCloudDrive: true)
    #expect(!places.contains("/Users/me/Library/Mobile Documents/com~apple~CloudDocs/a.txt"))
    #expect(places.contains("/Users/me/Library/Mobile Documents/com~apple~CloudDocs"))
    #expect(places.contains("/Users/me/Library/Preferences/a.plist"))
}

@Test(arguments: [".env", ".env.local", ".ENV", "server.pem", "id.key", "cert.p12", "store.JKS"])
func `SAFE-018 secret file`(name: String) {
    #expect(SecretFile.matches(name))
}

@Test(arguments: ["environment.txt", "keynote.pdf", "key", "report.pdf"])
func `SAFE-018 ordinary file is not a secret`(name: String) {
    #expect(!SecretFile.matches(name))
}

@Test func `SAFE-015 a missing or future date proves nothing`() {
    let now = Date(timeIntervalSince1970: 1_000_000_000)
    #expect(Age.days(since: nil, now: now) == nil)
    #expect(Age.days(since: now + 60, now: now) == nil)
    #expect(Age.days(since: now - 86_400 * 90, now: now) == 90)
    #expect(Age.days(since: now - 86_400 * 90 + 1, now: now) == 89)
}
