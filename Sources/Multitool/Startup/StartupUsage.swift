import Foundation

/// What one startup service costs: the process launchd reports plus all its
/// descendants (docs/startup-lot2-brief.md, section 3.4).
struct ServiceUsage: Equatable {
    var cpu: Double, memory: UInt64, energy: Double
    var diskRead: Double, diskWrite: Double, netIn: Double, netOut: Double
    var processCount: Int
    /// Processes of the service whose counters macOS refuses.
    var unreadable: Int
}

enum StartupUsage {
    /// Sums the root process and its descendants (by parent pid). Nil when the pid is not in `rows`.
    static func usage(rootPID: Int32, rows: [ProcessRow]) -> ServiceUsage? {
        guard rows.contains(where: { $0.pid == rootPID }) else { return nil }

        var children: [Int32: [ProcessRow]] = [:]
        for row in rows { children[row.ppid, default: []].append(row) }

        // Breadth-first walk; `seen` guards against cycles (pid reuse, bad ppid).
        var seen: Set<Int32> = [rootPID]
        var queue: [Int32] = [rootPID]
        var members: [ProcessRow] = rows.filter { $0.pid == rootPID }
        var index = 0
        while index < queue.count {
            let pid = queue[index]
            index += 1
            for child in children[pid] ?? [] where seen.insert(child.pid).inserted {
                members.append(child)
                queue.append(child.pid)
            }
        }

        var usage = ServiceUsage(cpu: 0, memory: 0, energy: 0, diskRead: 0, diskWrite: 0,
                                 netIn: 0, netOut: 0, processCount: members.count, unreadable: 0)
        for row in members {
            usage.cpu += row.cpu
            usage.memory += row.memory
            usage.energy += row.energy
            usage.diskRead += row.diskRead
            usage.diskWrite += row.diskWrite
            usage.netIn += row.netIn
            usage.netOut += row.netOut
            if !row.hasUsage { usage.unreadable += 1 }
        }
        return usage
    }
}
