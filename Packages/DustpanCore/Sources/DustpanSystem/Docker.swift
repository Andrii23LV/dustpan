import DustpanModel
import Foundation

/// Questions to Docker. Nothing here changes anything: the commands that do live in DustpanExecution.
package struct Docker: Sendable {
    private struct Context: Decodable {
        var name: String
        var isCurrent: Bool
        var endpoint: String

        enum CodingKeys: String, CodingKey {
            case name = "Name"
            case isCurrent = "Current"
            case endpoint = "DockerEndpoint"
        }
    }

    package var command: Command

    package static let installed: Docker? = [
        "/usr/local/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker",
    ].first { access($0, X_OK) == 0 }.map { Docker(executable: $0) }

    package init(executable: String) { command = Command(executable) }

    /// Never starts Docker.
    /// - Parameter host: `DOCKER_HOST` of the app. It overrides the context for the user's own commands,
    ///   so another computer there means that the user works with that one.
    package func state(host: String? = ProcessInfo.processInfo.environment["DOCKER_HOST"]) -> DockerState {
        if let host, !host.isEmpty, !Self.isLocal(host) { return .remote(name: host) }
        do {
            let list = try command.run(["context", "ls", "--format", "{{json .}}"]).output
            let contexts = try list.split(separator: UInt8(ascii: "\n")).map {
                try JSONDecoder().decode(Context.self, from: $0)
            }
            guard let current = contexts.first(where: \.isCurrent) else { return .unavailable("No current context") }
            guard Self.isLocal(current.endpoint) else { return .remote(name: current.name) }
            do {
                _ = try command.run(["--context", current.name, "version", "--format", "{{json .Server}}"])
                return .ready(context: current.name)
            } catch let failure as Command.Failure where failure.message.contains("Cannot connect to the Docker daemon")
            {
                return .notRunning
            }
        } catch let failure as Command.Failure {
            return .unavailable(failure.message.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    private static func isLocal(_ address: String) -> Bool { address.hasPrefix("unix://") }
}
