#if DEBUG
    import DustpanModel
    import Foundation

    /// A script that answers like Docker 28.3 and keeps its "images" in a folder, for the demo and the tests.
    /// The real Docker is never asked.
    public struct DemoDocker: Sendable {
        public let executable: String
        let folder: String

        /// - Parameter folder: a new folder that nobody else uses.
        public init(at folder: String) throws {
            self.folder = folder
            executable = folder + "/docker"
            for name in ["image", "container", "volume", "cache"] {
                try FileManager.default.createDirectory(
                    atPath: folder + "/" + name,
                    withIntermediateDirectories: true
                )
            }
            try Self.script.write(toFile: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable)
        }

        /// The script writes down every command, so that tests see what was asked.
        func commands() throws -> [String] {
            try String(contentsOfFile: folder + "/log", encoding: .utf8).split(separator: "\n").map(String.init)
        }

        private static let script = #"""
            #!/bin/sh
            cd "$(dirname "$0")" || exit 1
            echo "$*" >> log
            [ "$1" = --context ] && { [ "$2" = demo ] || { echo "unknown context" >&2; exit 1; }; shift 2; }
            [ -e off ] && [ "$1" != context ] && { echo "Cannot connect to the Docker daemon at unix:///demo. Is the docker daemon running?" >&2; exit 1; }
            find_() { grep -lF "\"$2\"" "$1"/*.json 2>/dev/null | head -1; }
            list() { comma=; for file in "$1"/*.df; do [ -e "$file" ] && { printf %s "$comma"; cat "$file"; comma=,; }; done; }
            case "$1 $2" in
            "context ls") echo "{\"Current\":true,\"DockerEndpoint\":\"$(cat endpoint 2>/dev/null || echo unix:///demo)\",\"Name\":\"demo\"}" ;;
            "version --format") echo '{"Version":"28.3.2"}' ;;
            "system df") printf '{"Images":['; list image; printf '],"Containers":['; list container
                printf '],"Volumes":['; list volume; printf '],"BuildCache":['; list cache; echo ']}' ;;
            "container ls") for file in container/*.json; do [ -e "$file" ] && basename "$file" .json; done; exit 0 ;;
            "image inspect" | "container inspect" | "volume inspect")
                [ -e "broken-$1" ] && { echo "Internal server error" >&2; exit 125; }
                kind=$1; shift 4; status=0
                for name; do
                    file=$(find_ "$kind" "$name")
                    if [ -n "$file" ]; then cat "$file"; else echo "No such $kind: $name" >&2; status=1; fi
                done
                exit $status ;;
            "image rm" | "container rm" | "volume rm")
                for name; do :; done
                [ "$(cat refuse-name 2>/dev/null)" = "$name" ] && { echo "Error response from daemon: conflict: $name" >&2; exit 1; }
                [ -e "refuse-$1" ] && { echo "Error response from daemon: conflict: $1 is in use" >&2; exit 1; }
                file=$(find_ "$1" "$name")
                [ -n "$file" ] || { echo "Error response from daemon: No such $1: $name" >&2; exit 1; }
                # One of several tags: only the tag goes.
                tags=$(sed -n 's/.*"RepoTags":\[\([^]]*\)\].*/\1/p' "$file")
                case "$tags" in
                *,*) rest=$(printf %s "$tags" | tr , '\n' | grep -vxF "\"$name\"" | paste -sd, -)
                    awk -v old="$tags" -v new="$rest" '{ i = index($0, old); print substr($0, 1, i - 1) new substr($0, i + length(old)) }' "$file" > new && mv new "$file" ;;
                *) rm "$file" "${file%.json}.df" ;;
                esac
                [ -e "lose-$1" ] && { echo "error during connect: EOF" >&2; exit 1; }; exit 0 ;;
            "builder prune") rm -f cache/*.df; echo "Total: 0B" ;;
            "buildx history")
                [ "$3" = ls ] && { [ -e built ] && echo demo/demo/record1; exit 0; }
                echo "{\"Name\":\"app\",\"Attachments\":[{\"Digest\":\"$(cat built)\",\"Type\":\"application/vnd.oci.image.index.v1+json\"}]}" ;;
            *) echo "unexpected: $*" >&2; exit 64 ;;
            esac
            """#

        // MARK: Things in it

        static func id(_ number: Int) -> String {
            String(format: "%04x", number * 4099) + String(repeating: "0", count: 60)
        }

        private static func text(_ date: Date?) -> String { date?.formatted(.iso8601) ?? "0001-01-01T00:00:00Z" }

        private func write(_ kind: String, _ name: String, json: [String: Any], usage: [String: Any]) throws {
            for (suffix, value) in [("json", json), ("df", usage)] {
                let options: JSONSerialization.WritingOptions = [.withoutEscapingSlashes, .sortedKeys]
                let data = try JSONSerialization.data(withJSONObject: value, options: options)
                try (data + Data("\n".utf8)).write(to: URL(filePath: "\(folder)/\(kind)/\(name).\(suffix)"))
            }
        }

        @discardableResult
        func addImage(
            _ number: Int,
            tags: [String],
            size: String,
            shared: String? = nil,
            created: Date,
            digest: Bool = true
        ) throws -> String {
            let id = "sha256:" + Self.id(number)
            let repositories = Set(tags.map { String($0.prefix { $0 != ":" && $0 != "@" }) }).sorted()
            try write(
                "image",
                Self.id(number),
                json: [
                    "Id": id, "RepoTags": tags, "Created": Self.text(created),
                    "RepoDigests": digest ? repositories.map { $0 + "@" + id } : [],
                ],
                usage: [
                    "ID": id, "Size": size, "UniqueSize": shared ?? size, "SharedSize": "0B", "Containers": "0",
                ]
            )
            return id
        }

        @discardableResult
        func addContainer(
            _ number: Int,
            name: String,
            image: String,
            status: String = "exited",
            size: String = "20.5kB (virtual 45.1kB)",
            finished: Date? = nil,
            volumes: [String] = []
        ) throws -> String {
            let id = Self.id(number)
            try write(
                "container",
                id,
                json: [
                    "Id": id, "Name": "/" + name, "Image": image, "Created": Self.text(finished),
                    "State": ["Status": status, "FinishedAt": Self.text(finished)],
                    "Mounts": volumes.map { ["Type": "volume", "Name": $0] },
                ],
                usage: ["ID": id, "Names": name, "Size": size, "State": status]
            )
            return id
        }

        func addVolume(_ name: String, size: String, created: Date, labels: [String: String]? = nil) throws {
            try write(
                "volume",
                name,
                json: [
                    "Name": name, "CreatedAt": Self.text(created), "Labels": labels ?? NSNull() as Any,
                    "Mountpoint": "/var/lib/docker/volumes/\(name)/_data",
                ],
                usage: ["Name": name, "Size": size, "Links": "0"]
            )
        }

        func addCache(_ name: String, size: String, used: Date, shared: Bool = false, type: String = "regular") throws {
            let date = Self.text(used).replacing("T", with: " ").replacing("Z", with: ".055032047 +0000 UTC")
            try write(
                "cache",
                name,
                json: [:],
                usage: [
                    "ID": name, "CacheType": type, "InUse": "false", "Shared": shared ? "true" : "false",
                    "LastUsedAt": date, "Size": size,
                ]
            )
        }

        func setBuilt(_ digest: String) throws {
            try digest.write(toFile: folder + "/built", atomically: true, encoding: .utf8)
        }

        /// What `--demo` shows.
        public func fill() throws {
            func ago(_ days: Int) -> Date { .now.addingTimeInterval(-Double(days) * 86_400) }
            try addCache("old", size: "14.2GB", used: ago(41))
            try addCache("new", size: "2.1GB", used: ago(3))
            let own = try addImage(1, tags: ["api-gateway:dev"], size: "6.8GB", shared: "5.9GB", created: ago(122))
            try setBuilt(own)
            try addImage(2, tags: ["node:18"], size: "1.1GB", created: ago(420))
            try addImage(3, tags: ["mongo:5"], size: "731MB", created: ago(580))
            try addImage(4, tags: ["web-client:1.4", "web-client:latest"], size: "512MB", created: ago(66))
            for number in 5...12 {
                try addImage(number, tags: [], size: "1.2GB", created: ago(number * 14), digest: false)
            }
            let postgres = try addImage(20, tags: ["postgres:16"], size: "731MB", created: ago(200))
            for (number, name) in ["api-tests", "web-client-e2e", "tmp-shell"].enumerated() {
                try addContainer(
                    30 + number,
                    name: name,
                    image: postgres,
                    size: "320MB",
                    finished: ago(52 + number * 9)
                )
            }
            try addContainer(40, name: "db", image: postgres, status: "running", volumes: ["api-gateway_pgdata"])
            try addVolume("api-gateway_pgdata", size: "28.2GB", created: ago(200))
            try addVolume("web-client_pgdata", size: "3.6GB", created: ago(310))
            try addVolume("old-shop_redis", size: "712MB", created: ago(402))
            try addVolume("uploads", size: "96MB", created: ago(95))
            for number in 50...61 {
                let labels = ["com.docker.volume.anonymous": ""]
                try addVolume(Self.id(number), size: "50.3MB", created: ago(number), labels: labels)
            }
        }
    }
#endif
