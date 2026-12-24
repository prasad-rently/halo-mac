import Foundation

// MARK: - PortEntry

struct PortEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let pid: Int32
    let processName: String
    let processPath: String?
    let port: Int
    let protocolType: String          // "TCP" or "UDP"
    let state: String                 // "LISTEN", "ESTABLISHED", etc.
    var friendlyName: String?         // user-assigned via named ports

    var displayName: String {
        if let friendly = friendlyName {
            return "\(processName) (\(friendly))"
        }
        return processName
    }
}

// MARK: - NamedPort

struct NamedPort: Codable, Identifiable, Equatable, Sendable {
    var id: Int { port }
    let port: Int
    let name: String
}

// MARK: - KillSignalPreference

enum KillSignalPreference: String, CaseIterable, Identifiable {
    case ask      = "Ask each time"
    case sigterm  = "Always SIGTERM"
    case sigkill  = "Always SIGKILL"

    var id: String { rawValue }
}

// MARK: - PortScanner

/// Scans for open ports by parsing `lsof` output.
/// Actor-isolated to prevent concurrent scan conflicts.
actor PortScanner {

    /// Scan all listening TCP and UDP ports.
    func scan() async -> [PortEntry] {
        let tcpEntries = await parseLsof(args: ["-iTCP", "-sTCP:LISTEN", "-P", "-n"])
        let udpEntries = await parseLsof(args: ["-iUDP", "-P", "-n"])

        // Deduplicate by (pid, port, protocol)
        var seen: Set<String> = []
        var result: [PortEntry] = []
        for entry in tcpEntries + udpEntries {
            let key = "\(entry.pid):\(entry.port):\(entry.protocolType)"
            if seen.insert(key).inserted {
                result.append(entry)
            }
        }
        return result.sorted { $0.port < $1.port }
    }

    /// Kill a process by PID.
    func killProcess(pid: Int32, force: Bool) async -> (Bool, String) {
        let signal = force ? "KILL" : "TERM"
        let result = ShellReader.run("/bin/kill", ["-\(signal)", String(pid)])

        if let failure = result.launchFailure {
            return (false, failure)
        }
        if result.didTimeOut {
            return (false, "Timed out trying to signal process \(pid).")
        }
        guard result.exitCode == 0 else {
            // `kill` reports the reason on stderr ("No such process",
            // "Operation not permitted"), which is exactly what the user needs
            // to see — previously it shared one pipe with stdout.
            let reason = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            return (false, reason.isEmpty ? "Failed to kill process \(pid)." : reason)
        }
        return (true, "Process \(pid) killed with SIG\(signal).")
    }

    // MARK: - Private

    private func parseLsof(args: [String]) async -> [PortEntry] {
        // `lsof` is the highest-volume tool Halo invokes: ~10 KB across 87 open
        // connections on the dev machine, so a heavily loaded Mac can approach
        // the 64 KB pipe buffer. It also writes permission-denied warnings to
        // stderr for other users' sockets. ShellReader drains both streams
        // concurrently and bounds the whole call — see its header.
        let result = ShellReader.run("/usr/sbin/lsof", args)
        guard result.launchFailure == nil else { return [] }
        let output = result.standardOutput

        return Self.parse(result.standardOutput).map { entry in
            PortEntry(id: entry.id, pid: entry.pid, processName: entry.processName,
                      processPath: getProcessPath(pid: entry.pid), port: entry.port,
                      protocolType: entry.protocolType, state: entry.state)
        }
    }

    /// Parses `lsof -i` output. TCP rows end with a state such as `(LISTEN)`, UDP rows don't,
    /// so the address is the last field that isn't a state. Process paths are filled in later.
    static func parse(_ output: String) -> [PortEntry] {
        var entries: [PortEntry] = []
        let lines = output.components(separatedBy: "\n")

        for line in lines.dropFirst() {  // skip header
            var parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            var state = "LISTEN"
            if let last = parts.last, last.hasPrefix("("), last.hasSuffix(")") {
                state = String(last.dropFirst().dropLast())
                parts.removeLast()
            }
            guard parts.count >= 9, let pid = Int32(parts[1]) else { continue }

            // NODE column says TCP or UDP
            let protocolType = parts[7].uppercased() == "UDP" ? "UDP" : "TCP"

            // NAME is "host:port", or "local->remote" for a connected socket: we want the local port
            let local = parts[8].components(separatedBy: "->")[0]
            guard let colon = local.lastIndex(of: ":"),
                  let port = Int(local[local.index(after: colon)...]), port > 0 else { continue }

            entries.append(PortEntry(id: UUID(), pid: pid, processName: parts[0], processPath: nil,
                                     port: port, protocolType: protocolType, state: state))
        }

        return entries
    }

    private func getProcessPath(pid: Int32) -> String? {
        // `ps` exits non-zero when the pid is already gone, which is a normal
        // race here (the process can exit between the lsof scan and this
        // lookup) — so a nil return is the right answer, not an error.
        guard let raw = ShellReader.output("/bin/ps", ["-p", String(pid), "-o", "comm="]) else {
            return nil
        }
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}
