/// What Resolve does with its clean feed, in words for the GradeLink window.
public enum FeedStatus: Equatable, Sendable {
    case resolveClosed
    /// Resolve runs, but GradeLink isn't picked in its Video Clean Feed menu.
    case notPicked
    /// Resolve hides the feed while another app is in front.
    case background
    case live
    /// macOS delivers no picture of the GradeLink display.
    case noCapture

    /// Resolve in front without a visible feed for this long means it is switched off.
    static let offAfter = 1.5

    /// `feedVisible` is nil when Resolve has no feed window. `activeFor`: seconds Resolve has been in front, nil when it isn't.
    public init(resolveRunning: Bool, feedVisible: Bool?, activeFor: Double?) {
        guard resolveRunning else { self = .resolveClosed; return }
        guard let feedVisible else { self = .notPicked; return }
        if feedVisible { self = .live; return }
        self = (activeFor ?? 0) >= Self.offAfter ? .notPicked : .background
    }

    public var title: String {
        switch self {
        case .resolveClosed: "GradeLink: Resolve isn't open"
        case .notPicked: "GradeLink: clean feed is off"
        case .background: "GradeLink: paused, Resolve is in the background"
        case .live: "GradeLink"
        case .noCapture: "GradeLink: no picture from macOS"
        }
    }

    /// Label of the button that helps, nil when none does.
    public var action: String? {
        switch self {
        case .notPicked: "Show Clean Feed Here"
        case .background: "Back to Resolve"
        case .resolveClosed, .live, .noCapture: nil
        }
    }

    public var symbol: String {
        switch self {
        case .resolveClosed: "film"
        case .notPicked: "rectangle.on.rectangle"
        case .background: "pause"
        case .live: "play"
        case .noCapture: "exclamationmark.triangle"
        }
    }

    /// The next two stand in the window while there is no picture yet.
    public var heading: String {
        switch self {
        case .resolveClosed: "Open DaVinci Resolve"
        case .notPicked: "No Clean Feed Yet"
        case .background: "Resolve Is in the Background"
        case .live: ""
        case .noCapture: "No Picture from macOS"
        }
    }

    public var hint: String {
        switch self {
        case .resolveClosed: "Then open a project."
        case .notPicked: "Workspace > Video Clean Feed > GradeLink"
        case .background: "It hides its clean feed while another app is in front."
        case .live: ""
        case .noCapture: "Log out and back in, then start GradeLink again."
        }
    }
}
