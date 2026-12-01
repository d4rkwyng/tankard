import Foundation

/// 0.9.7: one process as the kernel's process table gives it to an
/// unprivileged caller. Read with `sysctl(KERN_PROC_PID)`, which answers
/// for root-owned processes too; `proc_pidinfo(PROC_PIDTBSDINFO)` fails
/// with EPERM for them, and that made Stop Now blind to brew's sudo
/// children (the installer kept running unseen, scratch S0-e).
public struct ProcInfo: Sendable, Equatable {
    public var pid: pid_t
    public var ppid: pid_t
    public var pgid: pid_t
    /// Effective uid (`e_ucred.cr_uid`): 0 for sudo and what it runs as root.
    public var uid: uid_t
    /// Start time (`p_starttime`), which tells a process from a later one
    /// given the same pid.
    public var start: ProcessStart
    /// The executable's path (`proc_pidpath`), nil when it can't be read.
    public var path: String?

    public init(pid: pid_t, ppid: pid_t, pgid: pid_t, uid: uid_t, start: ProcessStart, path: String?) {
        self.pid = pid
        self.ppid = ppid
        self.pgid = pgid
        self.uid = uid
        self.start = start
        self.path = path
    }

    /// The executable's file name ("installer", "sudo", "curl").
    public var name: String { path.map { ($0 as NSString).lastPathComponent } ?? "" }
}

/// A process's start time (seconds and microseconds since the epoch).
public struct ProcessStart: Sendable, Equatable, Hashable {
    public var sec: UInt64
    public var usec: UInt64
    public init(sec: UInt64, usec: UInt64) {
        self.sec = sec
        self.usec = usec
    }
}

/// Whether a process group still has members, from `kill(-pgid, 0)`.
public enum GroupLiveness: Sendable, Equatable {
    case alive
    case gone

    /// `kill(-pgid, 0)`'s result: 0 or EPERM mean the group exists (EPERM:
    /// only root-owned members, which this user may not signal; before
    /// 0.9.7 that read as "gone"). ESRCH means no member is left. Any
    /// other error is treated as alive: never "gone" without proof.
    public static func from(killResult: Int32, errno err: Int32) -> GroupLiveness {
        if killResult == 0 { return .alive }
        return err == ESRCH ? .gone : .alive
    }
}

/// The process table, injected so tests can model a tree with root-owned
/// children (which a test can't create) and a group that never ends.
public protocol ProcessTable: Sendable {
    /// One process, nil when there is no such pid.
    func info(_ pid: pid_t) -> ProcInfo?
    /// Direct children of `pid`.
    func children(of pid: pid_t) -> [pid_t]
    /// The members of process group `pgid` (`proc_listpids(PROC_PGRP_ONLY)`).
    func members(ofGroup pgid: pid_t) -> [pid_t]
    /// `kill(-pgid, 0)`, read as `GroupLiveness`.
    func group(_ pgid: pid_t) -> GroupLiveness
    /// 0.9.7 (round 4): every pid (`proc_listallpids`).
    func allPids() -> [pid_t]
}

extension ProcessTable {
    /// 0.9.7 (round 4): every pid (a fake table lists none unless it says).
    public func allPids() -> [pid_t] { [] }

    /// Every descendant of `pid`, breadth first, at most 4096.
    public func descendants(of pid: pid_t) -> [pid_t] {
        var out: [pid_t] = []
        var queue = [pid]
        var seen: Set<pid_t> = [pid]
        while let p = queue.first, out.count < 4096 {
            queue.removeFirst()
            for k in children(of: p) where k > 0 && seen.insert(k).inserted {
                out.append(k)
                queue.append(k)
            }
        }
        return out
    }

    /// Info for every descendant that can still be read.
    public func tree(below pid: pid_t) -> [ProcInfo] {
        descendants(of: pid).compactMap { info($0) }
    }

    /// The same process as `start` says: still there, same start time.
    public func isSame(_ pid: pid_t, start: ProcessStart) -> Bool {
        info(pid)?.start == start
    }
}

/// The real table: sysctl, libproc and kill(2), all unprivileged.
public struct SystemProcessTable: ProcessTable {
    public init() {}

    public func info(_ pid: pid_t) -> ProcInfo? {
        guard pid > 0 else { return nil }
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0, kp.kp_proc.p_pid == pid else { return nil }
        let start = kp.kp_proc.p_starttime
        return ProcInfo(pid: pid, ppid: kp.kp_eproc.e_ppid, pgid: kp.kp_eproc.e_pgid,
                        uid: kp.kp_eproc.e_ucred.cr_uid,
                        start: ProcessStart(sec: UInt64(max(0, start.tv_sec)), usec: UInt64(max(0, start.tv_usec))),
                        path: Self.path(pid))
    }

    public func children(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 256)
        let n = buffer.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        guard n > 0 else { return [] }
        return buffer.prefix(Int(n)).filter { $0 > 0 }
    }

    public func members(ofGroup pgid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 512)
        let bytes = buffer.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pgid), $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0 else { return [] }
        let n = min(buffer.count, Int(bytes) / MemoryLayout<pid_t>.size)
        return buffer.prefix(n).filter { $0 > 0 }
    }

    public func allPids() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 128)
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return n > 0 ? pids.prefix(Int(n)).filter { $0 > 0 } : []
    }

    public func group(_ pgid: pid_t) -> GroupLiveness {
        guard pgid > 1 else { return .gone }
        let r = kill(-pgid, 0)
        return GroupLiveness.from(killResult: r, errno: r == 0 ? 0 : errno)
    }

    static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }
}
