import Foundation

/// Starts the receiver on the MacBook over SSH, so nobody has to touch it.
enum RemoteReceiver {
    static func start(target: String) -> Bool {
        let ssh = Process()
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "--", target,
                         "pgrep -x gradelink >/dev/null || open -n ~/Applications/GradeLink.app --stderr ~/Library/Logs/GradeLink.log --args receive"]
        ssh.standardInput = FileHandle.nullDevice
        do { try ssh.run() } catch { return false }
        ssh.waitUntilExit()
        return ssh.terminationStatus == 0
    }
}
