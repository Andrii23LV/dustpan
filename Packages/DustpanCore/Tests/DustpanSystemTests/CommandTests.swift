import Foundation
import Testing

@testable import DustpanSystem

@Test func `SAFE-012 an argument arrives exactly as it is`() throws {
    let argument = "a b; echo $(whoami) `id` \"'\n--x"
    let result = try Command("/bin/echo").run(["-n", argument])
    #expect(String(decoding: result.output, as: UTF8.self) == argument)
}

@Test func `SAFE-012 a command that hangs is stopped`() throws {
    let clock = ContinuousClock()
    let time = clock.measure {
        #expect { try Command("/bin/sleep").run(["30"], timeout: 0.3) } throws: { error in
            (error as? Command.Failure)?.isTimeout == true
        }
    }
    #expect(time < .seconds(3))
}

/// A test cannot put the Mac to sleep, so this one looks at which clock the code uses.
@Test func `SAFE-012 sleep of the Mac does not count as time of a command`() throws {
    let package = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL
    let code = try String(contentsOf: package.appending(path: "Sources/DustpanSystem/Command.swift"), encoding: .utf8)
    #expect(code.contains("SuspendingClock.now > deadline"))
    #expect(!code.contains("Date"))
}

@Test func `SAFE-012 only absolute paths, own environment, large output`() throws {
    #expect(throws: POSIXError.self) { try Command("echo").run([]) }
    let environment = try Command("/usr/bin/env", environment: ["A": "1"]).run([])
    let names = String(decoding: environment.output, as: UTF8.self).split(separator: "\n").map {
        String($0.prefix { $0 != "=" })
    }
    #expect(Set(names).subtracting(["__CF_USER_TEXT_ENCODING"]) == ["PATH", "LANG", "HOME", "A"])
    // More than a pipe holds, so it must be read while the command runs.
    #expect(try Command("/usr/bin/head").run(["-c", "3000000", "/dev/zero"]).output.count == 3_000_000)
}

@Test func `SAFE-012 a failure carries the status and the message`() throws {
    #expect { try Command("/bin/ls").run(["/no-such-folder"]) } throws: { error in
        guard let failure = error as? Command.Failure else { return false }
        return failure.status == 1 && failure.message.contains("No such file")
    }
    #expect(try Command("/usr/bin/false").run([], accepting: [1]).status == 1)
}

@Test func `SAFE-012 an answer that could not be read to the end is a failure`() {
    // The child keeps the pipe open after the program has ended.
    #expect { try Command("/bin/sh").run(["-c", "echo half; sleep 4 & exit 0"]) } throws: { error in
        (error as? Command.Failure)?.isTimeout == true
    }
}

@Test func `FR-109 git finds filters installed with Homebrew`() {
    let path = Git(executable: "/x").command.environment["PATH"] ?? ""
    #expect(path.contains("/opt/homebrew/bin") && path.contains("/usr/local/bin"))
}
