/// Whether the Docker section can work now (FR-200, FR-201).
public enum DockerState: Hashable, Codable, Sendable {
    /// On this Mac. The context goes into every command.
    case ready(context: String)
    case notInstalled
    case notRunning
    /// Another computer: nothing is shown and nothing is removed there.
    case remote(name: String)
    case unavailable(String)
}
