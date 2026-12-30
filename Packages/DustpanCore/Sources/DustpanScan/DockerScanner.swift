import DustpanModel
import DustpanSystem

/// What is in the local Docker. Only asks; nothing here can change anything.
public struct DockerScanner: Sendable {
    private let docker: Docker?

    /// - Parameter executable: another program instead of the installed Docker, for the demo.
    public init(executable: String? = nil) {
        docker = executable.map(Docker.init(executable:)) ?? .installed
    }

    /// - Returns: no content unless Docker is ready.
    @concurrent public func scan() async -> (state: DockerState, content: DockerContent?) {
        guard let docker else { return (.notInstalled, nil) }
        let state = docker.state()
        guard case .ready(let context) = state else { return (state, nil) }
        do {
            return (state, try docker.content(context: context))
        } catch let failure as Command.Failure {
            return (.unavailable(failure.message), nil)
        } catch {
            return (.unavailable(error.localizedDescription), nil)
        }
    }
}
