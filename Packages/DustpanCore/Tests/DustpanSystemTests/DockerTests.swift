import DustpanModel
import Foundation
import Testing

@testable import DustpanSystem

/// A script instead of Docker. The answers are recorded from Docker 28.3 (names changed).
private func docker(context: String, version: String) throws -> Docker {
    let file = URL.temporaryDirectory.appending(path: "dustpan-docker-\(UUID().uuidString)")
    let script = """
        #!/bin/sh
        case "$*" in
        "context ls --format {{json .}}") \(context) ;;
        "--context local version --format {{json .Server}}") \(version) ;;
        *) echo "unexpected: $*" >&2; exit 64 ;;
        esac
        """
    try script.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    return Docker(executable: file.path)
}

private func contexts(_ endpoint: String) -> String {
    """
    echo '{"Current":false,"Description":"","DockerEndpoint":"unix:///var/run/docker.sock","Error":"","Name":"default"}'
    echo '{"Current":true,"Description":"","DockerEndpoint":"\(endpoint)","Error":"","Name":"local"}'
    """
}

private let off = """
    echo null
    echo "Cannot connect to the Docker daemon at unix:///x.sock. Is the docker daemon running?" >&2; exit 1
    """

@Test func `ERR-003 FR-200 Docker that is off is not an error`() throws {
    let docker = try docker(context: contexts("unix:///x.sock"), version: off)
    defer { try? FileManager.default.removeItem(atPath: docker.command.executable) }
    #expect(docker.state(host: nil) == .notRunning)
}

@Test func `FR-201 the current local context is used by name`() throws {
    let docker = try docker(context: contexts("unix:///x.sock"), version: "echo '{\"Version\":\"28.3.2\"}'")
    defer { try? FileManager.default.removeItem(atPath: docker.command.executable) }
    #expect(docker.state(host: nil) == .ready(context: "local"))
    #expect(docker.state(host: "unix:///other.sock") == .ready(context: "local"))
    #expect(docker.state(host: "tcp://10.0.0.1:2375") == .remote(name: "tcp://10.0.0.1:2375"))
}

@Test(arguments: ["tcp://10.0.0.1:2376", "ssh://user@server", "npipe:////./pipe/docker", ""])
func `FR-201 another computer is never asked`(endpoint: String) throws {
    let docker = try docker(context: contexts(endpoint), version: "echo asked >&2; exit 65")
    defer { try? FileManager.default.removeItem(atPath: docker.command.executable) }
    #expect(docker.state(host: nil) == .remote(name: "local"))
}

@Test func `ERR-003 any other failure is shown as it is`() throws {
    let docker = try docker(context: "echo 'broken config' >&2; exit 1", version: off)
    defer { try? FileManager.default.removeItem(atPath: docker.command.executable) }
    #expect(docker.state(host: nil) == .unavailable("broken config"))
}

@Test func `SAFE-012 a name like an option never reaches Docker`() throws {
    // The script would answer with "unexpected".
    let docker = try docker(context: ":", version: ":")
    for name in ["--help", ""] {
        #expect { try docker.volumes("local", names: [name]) } throws: { error in
            (error as? Command.Failure)?.message.contains("Unexpected name") == true
        }
    }
}

@Test func `SAFE-012 an impossible size does not stop the app`() {
    #expect(Docker.bytes("99999999999999999999GB") == 0)
    #expect(Docker.bytes("2.5GB") == 2_500_000_000)
}
