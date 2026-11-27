import Foundation
import R1RelayCore

// r1-relay — relay server for the R1 presentation remote (PRD §5, REL-*).
//
// Usage: r1-relay [--port 8787] [--host 127.0.0.1]
//
// It listens on the loopback address; expose it on the tailnet with
//   tailscale serve --bg --https=443 http://127.0.0.1:8787

setvbuf(stdout, nil, _IOLBF, 0) // line-buffered so launchd log files update immediately

var port: UInt16 = 8787
var host = "127.0.0.1"

var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let flag = arguments.removeFirst()
    switch flag {
    case "--port":
        guard let value = arguments.first, let parsed = UInt16(value) else {
            FileHandle.standardError.write(Data("--port needs a number\n".utf8))
            exit(2)
        }
        port = parsed
        arguments.removeFirst()
    case "--host":
        guard let value = arguments.first else {
            FileHandle.standardError.write(Data("--host needs an address\n".utf8))
            exit(2)
        }
        host = value
        arguments.removeFirst()
    case "--help", "-h":
        print("Usage: r1-relay [--port 8787] [--host 127.0.0.1]")
        exit(0)
    default:
        FileHandle.standardError.write(Data("Unknown option: \(flag)\n".utf8))
        exit(2)
    }
}

let formatter = ISO8601DateFormatter()
formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

func logLine(_ text: String) {
    print("\(formatter.string(from: Date())) \(text)")
}

let server = RelayServer(host: host, port: port)
server.engine.log = logLine
server.onReady = { bound in logLine("ev=listening host=\(host) port=\(bound)") }
server.onFailure = { error in
    logLine("ev=listener_failed error=\(error)")
    exit(1)
}

do {
    try server.start()
} catch {
    logLine("ev=start_failed error=\(error)")
    exit(1)
}

signal(SIGTERM) { _ in exit(0) }
signal(SIGINT) { _ in exit(0) }
dispatchMain()
