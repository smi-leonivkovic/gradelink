import Foundation

/// Starts the receiver on the MacBook over SSH, so nobody has to touch it. If the menu bar switch runs there,
/// it switches that on, so its icon and ⌃⌥⌘G can switch it off again.
enum RemoteReceiver {
    static func start(target: String) -> Bool {
        let ssh = Process()
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "--", target,
                         "pgrep -f 'MacOS/gradelink[ ]receive' >/dev/null || ~/Applications/GradeLink.app/Contents/MacOS/gradelink on || "
                         + "open -n ~/Applications/GradeLink.app --stderr ~/Library/Logs/GradeLink.log --args receive"]
        ssh.standardInput = FileHandle.nullDevice
        do { try ssh.run() } catch { return false }
        ssh.waitUntilExit()
        return ssh.terminationStatus == 0
    }
}
