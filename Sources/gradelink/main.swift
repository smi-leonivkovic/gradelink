import Cocoa
import GradeLinkCore
import ServiceManagement

let usage = """
gradelink menu                            MacBook: on/off switch in the menu bar, ⌃⌥⌘G also switches
gradelink on | off                        MacBook: switch the menu bar instance on or off
gradelink receive                         MacBook: show the Studio's picture (S: stats, Esc: quit)
gradelink local [--format vertical|wide]  One Mac only: a GradeLink display for Resolve's clean feed, shown in a window
                                          on the same Mac. Default vertical.
gradelink send [--to <ip>] [--ssh <host>]  Studio: create the display and stream it. --ssh starts the MacBook side.
    Both are remembered, so afterwards opening the app is enough.
  --mode sdr|hdr  default sdr
gradelink check --to <ip>                 Studio: measure picture, speed and latency end to end
  --hz <n>        refresh rate of the virtual display, default 50 (use 48 for 24 fps, 60 for 30)
  --below-notch yes  3024 x 1890, starts below the notch (default no: the full 3024 x 1964)
  --seconds <n>   length of each speed measurement in check, default 10
  --format panel16  16-inch MacBook Pro instead of 14-inch
Without a command (opening the app): the menu bar item. The first time it asks what this Mac does. A Mac that sends to a
MacBook waits in the menu bar and asks when the MacBook is connected.
Log: ~/Library/Logs/GradeLink.log
"""

struct Options {
    var command: String
    var host: String?
    var mode = ColorMode.sdr
    var hz = 50.0
    var seconds = 10.0
    var belowNotch = false
    var ssh: String?
    var format: StreamFormat?

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        // LaunchServices and Xcode add arguments such as -NSDocumentRevisionsDebugMode.
        if let first = rest.first, !first.hasPrefix("-") {
            command = first
            rest = rest.dropFirst()
        } else {
            var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
            CGGetOnlineDisplayList(16, &ids, &count)
            let isLaptop = ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) != 0 }
            command = !isLaptop && UserDefaults.standard.string(forKey: "host") != nil ? "wait" : "menu"
        }
        guard ["menu", "on", "off", "receive", "local", "send", "wait", "check"].contains(command) else { throw LinkError(usage) }
        while let key = rest.popFirst() {
            guard let value = rest.popFirst() else { throw LinkError(usage) }
            switch key {
            case "--to": host = value
            case "--format":
                guard let format = StreamFormat(rawValue: value), format.isWindowed == (command == "local") else { throw LinkError(usage) }
                self.format = format
            case "--ssh": ssh = value
            case "--mode":
                guard let mode = ColorMode(name: value) else { throw LinkError(usage) }
                self.mode = mode
            case "--hz":
                guard let hz = Double(value), (24 ... 120).contains(hz) else { throw LinkError(usage) }
                self.hz = hz
            case "--below-notch":
                guard ["yes", "no"].contains(value) else { throw LinkError(usage) }
                belowNotch = value == "yes"
            case "--seconds":
                guard let seconds = Double(value), seconds > 0 else { throw LinkError(usage) }
                self.seconds = seconds
            default: throw LinkError(usage)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let options: Options
    private var receiver: Receiver?
    private var menu: SenderMenu?
    private var menuSwitch: MenuSwitch?
    private var localSender: Sender?
    private var localFormat: StreamFormat?
    private var launchedAtLogin = false
    private var parentWatch: DispatchSourceProcess?

    init(options: Options) { self.options = options }

    func applicationWillFinishLaunching(_: Notification) {
        // The open event only exists while launching.
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_: Notification) {
        Task { @MainActor in
            do { try await run() } catch {
                log("\(error)")
                // Without a terminal nobody would see why it closed.
                if isatty(STDERR_FILENO) == 0, options.command != "check" { showProblem(error) }
                exit(1)
            }
        }
    }

    /// Opened again in the Finder while it waits in the menu bar.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        menuSwitch?.openedByHand()
        return false
    }

    func applicationWillTerminate(_: Notification) {
        log("Quitting")
        // The capture first: a display that goes away under a running capture can stay behind in macOS.
        localSender?.stop()
        receiver?.stop()
        menuSwitch?.stop()
    }

    /// Started by the menu bar item: without it nothing could switch this process off, so it goes along.
    private func followParent() {
        guard ProcessInfo.processInfo.environment["GRADELINK_NO_STATUS_ITEM"] != nil else { return }
        let source = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        source.resume()
        parentWatch = source
    }

    /// Resolve gets one square display for both formats: a 1080 x 1920 and a 1920 x 1080 timeline both fit it pixel for pixel,
    /// and the window shows only its own part. Resolve doesn't resize its feed when a display changes, so it must not change.
    private static let localSide = 1920

    private func startLocal(_ format: StreamFormat) async throws {
        receiver?.crop(to: format, of: CGRect(x: 0, y: 0, width: Self.localSide, height: Self.localSide))
        let sender = Sender(host: Link.loopbackHost, mode: options.mode, refreshRate: options.hz, width: Self.localSide, height: Self.localSide, windowed: true)
        sender.link = .loopback
        sender.feed.setRequiresFeed(true)
        sender.onStatus = { [weak self] in self?.receiver?.setStatus($0, hasPicture: $1) }
        sender.onUserStop = { NSApp.terminate(nil) }
        sender.onFeedArea = { [weak self] in
            self?.receiver?.crop(of: $0)
            self?.localSender?.sendAgain()
        }
        localFormat = format
        // Set before starting, so quitting halfway cleans up as well.
        localSender = sender
        try await sender.start()
    }

    private func switchLocal(to format: StreamFormat) {
        guard format != localFormat, format.isWindowed else { return }
        log("Switching to \(format.rawValue)")
        localFormat = format
        receiver?.crop(to: format)
        localSender?.sendAgain()
        DistributedNotificationCenter.default().postNotificationName(Settings.formatChanged, object: format.rawValue, userInfo: nil, deliverImmediately: true)
    }

    private func run() async throws {
        log("GradeLink \(appVersion), \(options.command), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        followParent()
        if options.command == "menu" {
            if !InstanceLock.acquire("menu") {
                // Opening the app again while it waits in the menu bar switches it on.
                MenuSwitch.post(MenuSwitch.onNotification, object: "opened")
                exit(0)
            }
            menuSwitch = MenuSwitch()
            // Opened by hand means: show the picture. Opened at login it waits switched off.
            if launchedAtLogin { menuSwitch?.openedAtLogin() } else { menuSwitch?.openedByHand() }
            return
        }
        if options.command == "local" {
            guard InstanceLock.acquire("local") else { throw LinkError("A GradeLink window is already open on this Mac.") }
            // Both ends in this process, over loopback. Always a window: full screen would cover Resolve itself.
            receiver = try Receiver(link: .loopback)
            receiver?.offerPicker { [weak self] in self?.switchLocal(to: $0) }
            receiver?.start()
            try await startLocal(options.format ?? .vertical)
            log("In Resolve: Workspace > Video Clean Feed > GradeLink")
            return
        }
        if options.command == "receive" {
            receiver = try Receiver()
            receiver?.start()
            return
        }
        let defaults = UserDefaults.standard
        guard let host = options.host ?? defaults.string(forKey: "host") else {
            throw LinkError("First start needs the MacBook's Thunderbolt address: gradelink send --to <ip>")
        }
        if options.command == "check" {
            let size = (options.format ?? .panel).size(belowNotch: options.belowNotch)
            exit(try await runCheck(host: host, refreshRate: options.hz, seconds: options.seconds, width: size.width, height: size.height) ? 0 : 1)
        }
        defaults.set(host, forKey: "host")
        if let ssh = options.ssh { defaults.set(ssh, forKey: "ssh") }
        if options.command == "wait", !defaults.bool(forKey: "loginItemOffered") {
            // It can only ask on connect while it runs. Once, so switching it off in the menu lasts.
            defaults.set(true, forKey: "loginItemOffered")
            do { try SMAppService.mainApp.register() } catch { log("Open at login: \(error)") }
        }
        let options = options, target = defaults.string(forKey: "ssh")
        menu = SenderMenu(host: host, mode: options.mode, startNow: options.command == "send") { mode, format in
            let size = format.size(belowNotch: options.belowNotch)
            let sender = Sender(host: host, mode: mode, refreshRate: options.hz, width: size.width, height: size.height, windowed: format.isWindowed)
            sender.sshTarget = target
            return sender
        }
    }
}

do {
    let options = try Options(Array(CommandLine.arguments.dropFirst()))
    setvbuf(stdout, nil, _IOLBF, 0)
    if options.command == "on" || options.command == "off" {
        guard MenuSwitch.isRunning() else {
            print("GradeLink isn't open in the menu bar")
            exit(1)
        }
        MenuSwitch.post(options.command == "on" ? MenuSwitch.onNotification : MenuSwitch.offNotification)
        exit(0)
    }
    let delegate = MainActor.assumeIsolated { AppDelegate(options: options) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    // Without this, `kill` would leave the MacBook in the reference preset.
    signal(SIGTERM, SIG_IGN)
    let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    terminate.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    terminate.resume()
    withExtendedLifetime((delegate, terminate)) { app.run() }
} catch {
    print(error)
    exit(2)
}
