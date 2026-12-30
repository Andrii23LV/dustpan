/// The only caches the app knows (FR-130). Everything else in hidden folders and Library stays protected.
public enum Cache: String, Codable, CaseIterable, Sendable {
    case derivedData, npm, npx, pnpmStore, pnpmMetadata, yarn, yarnBerry, bun, uv, pip, homebrew, nodeGyp, nvm
    case torch, rembg

    /// Relative to the home folder.
    public var path: String {
        switch self {
        case .derivedData: "Library/Developer/Xcode/DerivedData"
        case .npm: ".npm/_cacache"
        case .npx: ".npm/_npx"
        case .pnpmStore: "Library/pnpm/store"
        case .pnpmMetadata: "Library/Caches/pnpm"
        case .yarn: "Library/Caches/Yarn"
        case .yarnBerry: ".yarn/berry/cache"
        case .bun: ".bun/install/cache"
        case .uv: ".cache/uv"
        case .pip: "Library/Caches/pip"
        case .homebrew: "Library/Caches/Homebrew"
        case .nodeGyp: "Library/Caches/node-gyp"
        case .nvm: ".nvm/.cache"
        case .torch: ".cache/torch"
        case .rembg: ".rembg"
        }
    }

    /// Models may be the user's own, and then nothing downloads them again (SAFE-010).
    public var restoresItself: Bool { self != .torch && self != .rembg }
}
