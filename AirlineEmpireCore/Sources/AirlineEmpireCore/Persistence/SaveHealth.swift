import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Why a save did not complete, sorted into what the player can do about it.
///
/// The same failure needs different advice. A full disk is fixed by freeing
/// storage and saving again; a state that failed its integrity check will be
/// refused on every retry, and telling that player to "free some storage"
/// (which the app used to say for every failure) sends them after a problem
/// they do not have.
public struct SaveFailure: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The device ran out of space (or quota). Retrying after freeing
        /// storage works; exporting a backup elsewhere may too.
        case storageFull
        /// The state broke an invariant. No retry will save it.
        case integrity
        /// The state names content this build does not have. No retry will.
        case missingContent
        /// Anything else the file system said: worth retrying.
        case other
    }

    public let kind: Kind
    /// What happened, for the player.
    public let message: String
    /// The technical account, for logs only.
    public let detail: String

    public init(kind: Kind, message: String, detail: String) {
        self.kind = kind
        self.message = message
        self.detail = detail
    }

    public init(_ error: any Error) {
        if let save = error as? SaveError {
            switch save {
            case .failedIntegrityCheck:
                self.init(kind: .integrity,
                          message: "Something in this airline's records does not add up, so the game stopped saving to keep your last good save safe.",
                          detail: save.technicalDetail)
            case .missingContent:
                self.init(kind: .missingContent,
                          message: save.errorDescription ?? "This airline uses content this version of the game does not have.",
                          detail: save.technicalDetail)
            default:
                self.init(kind: .other,
                          message: save.errorDescription ?? "The save could not be written.",
                          detail: save.technicalDetail)
            }
            return
        }
        let detail = String(describing: error)
        if Self.isOutOfSpace(error) {
            self.init(kind: .storageFull, message: "This device is out of storage space.",
                      detail: detail)
        } else {
            self.init(kind: .other, message: "The save file could not be written.",
                      detail: detail)
        }
    }

    /// What to do next, in one sentence.
    public var advice: String {
        switch kind {
        case .storageFull:
            "Free some storage on this device, then try Save now again."
        case .integrity:
            "Your last good save is unchanged and still opens from the menu. If this keeps happening, please contact support."
        case .missingContent:
            "Update the app to keep saving this airline."
        case .other:
            "Try Save now again, or export a backup to keep a copy outside the app."
        }
    }

    /// Whether trying again (or exporting) can possibly succeed. An integrity
    /// or content refusal is the same refusal on every attempt.
    public var retryCanHelp: Bool {
        kind == .storageFull || kind == .other
    }

    /// ENOSPC / EDQUOT however Foundation wrapped it: a `POSIXError`, a
    /// `CocoaError(.fileWriteOutOfSpace)`, or either as an underlying error.
    static func isOutOfSpace(_ error: any Error, depth: Int = 0) -> Bool {
        if let posix = error as? POSIXError {
            return posix.code == .ENOSPC || posix.code == .EDQUOT
        }
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteOutOfSpace {
            return true
        }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) || ns.code == Int(EDQUOT) {
            return true
        }
        if ns.domain == NSCocoaErrorDomain, ns.code == CocoaError.Code.fileWriteOutOfSpace.rawValue {
            return true
        }
        guard depth < 4, let underlying = ns.userInfo[NSUnderlyingErrorKey] as? any Error else {
            return false
        }
        return isOutOfSpace(underlying, depth: depth + 1)
    }
}

/// Whether the session's saves are landing (CORE-01).
///
/// A failed autosave used to set a string nobody read: the player kept
/// playing for hours on a game that had stopped saving, and the next launch
/// opened the last good save. This is what the session now publishes after
/// every attempt, so the app can say so while it still matters.
public struct SaveHealth: Equatable, Sendable {
    /// Which kind of save the last attempt was.
    public enum Attempt: Equatable, Sendable {
        case autosave
        case explicit
    }

    /// Failed attempts in a row; zero once one succeeds.
    public let consecutiveFailures: Int
    /// The most recent failure, nil while saves succeed.
    public let lastFailure: SaveFailure?
    /// The kind of the most recent attempt, nil before the first.
    public let lastAttempt: Attempt?

    public init(consecutiveFailures: Int, lastFailure: SaveFailure?, lastAttempt: Attempt?) {
        self.consecutiveFailures = consecutiveFailures
        self.lastFailure = lastFailure
        self.lastAttempt = lastAttempt
    }

    public static let healthy = SaveHealth(consecutiveFailures: 0, lastFailure: nil,
                                           lastAttempt: nil)

    public var isFailing: Bool { lastFailure != nil }

    /// Worth interrupting play for, gently. One failed write can be a blip
    /// the next game day's autosave repairs; two in a row is a pattern. A
    /// refusal no retry can fix is worth saying at once.
    public var needsAttention: Bool {
        guard let lastFailure else { return false }
        return consecutiveFailures >= 2 || !lastFailure.retryCanHelp
    }

    func recording(_ error: (any Error)?, attempt: Attempt) -> SaveHealth {
        guard let error else {
            return SaveHealth(consecutiveFailures: 0, lastFailure: nil, lastAttempt: attempt)
        }
        return SaveHealth(consecutiveFailures: consecutiveFailures + 1,
                          lastFailure: SaveFailure(error), lastAttempt: attempt)
    }
}
