import DustpanModel
import Foundation

extension DockerItem.Kind {
    var symbol: String {
        switch self {
        case .image: ItemKind.dockerImage.symbol
        case .container: ItemKind.dockerContainer.symbol
        case .volume: ItemKind.dockerVolume.symbol
        case .buildCache: ItemKind.dockerCache.symbol
        }
    }
}

extension DockerItem {
    var shortID: String { String(id.replacing("sha256:", with: "").prefix(12)) }

    var title: String {
        switch kind {
        case .buildCache: String(localized: "Build cache")
        case .image where name.isEmpty: String(localized: "Untagged image \(shortID)")
        case .volume where isAnonymous: String(localized: "Unnamed volume \(shortID)")
        default: name.escaped
        }
    }

    /// Every tag that will go (FR-210), and the dates.
    func details(separator: String) -> String {
        var parts: [String] = []
        if tags.count > 1 { parts += tags.map(\.escaped) }
        switch kind {
        case .buildCache: parts.append("docker builder prune --filter until=720h")
        case .container: if let stoppedAt { parts.append(String(localized: "Stopped \(stoppedAt.agoText)")) }
        case .image, .volume: if let createdAt { parts.append(String(localized: "Created \(createdAt.agoText)")) }
        }
        return parts.joined(separator: separator)
    }
}

extension Date {
    /// "4 months ago"
    var agoText: String { formatted(.relative(presentation: .numeric)) }
}

extension DockerContent.Row {
    var title: String {
        switch id {
        case .untaggedImages: String(localized: "\(items.count) untagged images")
        case .stoppedContainers: String(localized: "\(items.count) stopped containers")
        case .unnamedVolumes: String(localized: "\(items.count) unnamed volumes")
        case .buildCache, .item: items[0].title
        }
    }

    var subtitle: String {
        switch id {
        case .buildCache: return String(localized: "Not used for over 30 days")
        case .stoppedContainers:
            guard let date = items.compactMap(\.stoppedAt).max() else { return "" }
            return items.count == 1
                ? String(localized: "Stopped \(date.agoText)")
                : String(localized: "The last one stopped \(date.agoText)")
        case .untaggedImages, .unnamedVolumes, .item:
            guard let date = items.compactMap(\.createdAt).max() else { return "" }
            return items.count == 1
                ? String(localized: "Created \(date.agoText)") : String(localized: "The newest created \(date.agoText)")
        }
    }

    var reason: LocalizedStringResource {
        switch id {
        case .buildCache: return "Intermediate build layers"
        case .untaggedImages: return "Left from old builds"
        case .stoppedContainers: return "Not running"
        case .unnamedVolumes: return "No containers"
        case .item:
            guard items[0].kind == .volume else { return "No containers" }
            guard let purpose = items[0].purpose else { return "Purpose unknown" }
            return "Looks like \(purpose) data"
        }
    }

    /// FR-215
    var recovery: LocalizedStringResource {
        switch id {
        case .buildCache: "Will be made again"
        case .untaggedImages, .stoppedContainers, .unnamedVolumes: "Can't be restored"
        case .item where items[0].kind == .volume: "Can't be restored"
        case .item where items[0].pullReferences.isEmpty: "Rebuild only"
        case .item: "docker pull, if the registry has it"
        }
    }
}

extension DockerModel.Confirmation {
    var question: LocalizedStringResource {
        guard items.count == 1 else {
            return isVolumes ? "Delete \(items.count) volumes?" : "Delete \(items.count) items?"
        }
        return "Delete “\(items[0].title)”?"
    }
}
