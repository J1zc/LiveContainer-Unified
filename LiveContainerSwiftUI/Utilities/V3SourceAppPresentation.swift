import Foundation
import CoreFoundation

// Pure presentation policies shared by the source catalog and developer-data UI.
// Neither policy performs a portal request or changes installation/signing state.
enum V3SourceVersionPolicy {
    private struct Version {
        let core: [UInt64]
        let prerelease: [String]
        init?(_ raw: String) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.utf8.count <= 128 else { return nil }
            let buildParts = value.split(separator: "+", omittingEmptySubsequences: false)
            guard buildParts.count <= 2 else { return nil }
            if buildParts.count == 2 {
                guard buildParts[1].split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                    !$0.isEmpty && $0.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
                }) else { return nil }
            }
            let withoutBuild = buildParts[0]
            let parts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false)
            guard (1...3).contains(numbers.count), numbers.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }) else { return nil }
            let parsed = numbers.compactMap { UInt64($0) }
            guard parsed.count == numbers.count else { return nil }
            core = parsed + Array(repeating: 0, count: 3 - parsed.count)
            prerelease = parts.count == 2 ? parts[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init) : []
            guard prerelease.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) }) else { return nil }
            guard !prerelease.contains(where: { $0.count > 1 && $0.first == "0" && $0.allSatisfy(\.isNumber) }) else { return nil }
        }
    }

    // Unknown/non-numeric schemes are deliberately not advertised as upgrades.
    static func isUpgrade(installed: String, available: String) -> Bool {
        guard let old = Version(installed), let new = Version(available) else { return false }
        for (lhs, rhs) in zip(new.core, old.core) where lhs != rhs { return lhs > rhs }
        if new.prerelease.isEmpty { return !old.prerelease.isEmpty }
        if old.prerelease.isEmpty { return false }
        for (lhs, rhs) in zip(new.prerelease, old.prerelease) where lhs != rhs {
            let leftNumeric = lhs.allSatisfy(\.isNumber), rightNumeric = rhs.allSatisfy(\.isNumber)
            if leftNumeric && rightNumeric {
                let left = lhs.drop(while: { $0 == "0" }), right = rhs.drop(while: { $0 == "0" })
                if left.count != right.count { return left.count > right.count }
                if left != right { return left.lexicographicallyPrecedes(right) == false }
                continue
            }
            if leftNumeric { return false }
            if rightNumeric { return true }
            return lhs > rhs
        }
        return new.prerelease.count > old.prerelease.count
    }
}

struct V3DeveloperAppID: Identifiable {
    let id: String
    let name: String
    let bundleID: String
    let expirationDate: Date?

    init?(_ row: [String: Any]) {
        guard let identifier = row["identifier"] as? String, !identifier.isEmpty else { return nil }
        id = identifier
        name = row["name"] as? String ?? ""
        bundleID = row["bundleID"] as? String ?? ""
        // A missing date is unknown, not a fabricated seven-day lifetime or a
        // promise of an unlimited paid-account App ID.
        expirationDate = (row["expirationDate"] as? Date).flatMap {
            $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil
        }
    }

    func remainingSeconds(at now: Date) -> TimeInterval? {
        expirationDate.map { max(0, $0.timeIntervalSince(now)) }
    }
}

// Account-level App ID capacity as reported by the embedded SideStore service.
// Every number is either an observed portal count or the documented
// free-account policy; a paid/unknown limit is absent rather than guessed.
struct V3DeveloperCapacity: Equatable {
    enum Authority: String { case authoritative, cached, stale, unavailable }
    enum Availability: Equatable {
        case exact(Int)
        case upperBound(Int)
        case unknown(String)
    }

    let accountType: String
    let teamIdentifier: String?
    let applicableLimit: Int?
    let limitBasis: String
    let registeredAppIDs: Int?
    let expiredAppIDs: Int?
    let availability: Availability
    let activeAppLimit: Int?
    let activeAppUsage: Int?
    let activeAppLimitIncludesExtensions: Bool
    let observedAt: Date?
    let authority: Authority

    init?(_ row: [String: Any]) {
        guard let accountType = row["accountType"] as? String, !accountType.isEmpty,
              let availabilityKind = row["availabilityKind"] as? String else { return nil }
        let number: (Any?) -> Int? = { value in
            guard let raw = value as? NSNumber, CFGetTypeID(raw) != CFBooleanGetTypeID() else { return nil }
            let parsed = raw.intValue
            return parsed >= 0 ? parsed : nil
        }
        switch availabilityKind {
        case "exact":
            guard let value = number(row["availableAppIDs"]) else { return nil }
            availability = .exact(value)
        case "upperBound":
            guard let value = number(row["availableAppIDs"]) else { return nil }
            availability = .upperBound(value)
        case "unknown":
            availability = .unknown(row["unknownReason"] as? String ?? "unknown")
        default:
            return nil
        }
        self.accountType = accountType
        self.teamIdentifier = row["teamIdentifier"] as? String
        self.applicableLimit = number(row["applicableLimit"])
        self.limitBasis = row["limitBasis"] as? String ?? ""
        self.registeredAppIDs = number(row["registeredAppIDs"])
        self.expiredAppIDs = number(row["expiredAppIDs"])
        self.activeAppLimit = number(row["activeAppLimit"])
        self.activeAppUsage = number(row["activeAppUsage"])
        self.activeAppLimitIncludesExtensions = row["activeAppLimitIncludesExtensions"] as? Bool ?? false
        self.observedAt = (row["observedAt"] as? Date).flatMap {
            $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil
        }
        self.authority = (row["authority"] as? String).flatMap(Authority.init) ?? .unavailable
    }

    static let freshness: TimeInterval = 5 * 60

    var isFreeAccount: Bool { accountType == "free" }

    // Age is evaluated at presentation time: an old success is never shown as
    // current just because it once was.
    func authority(at now: Date) -> Authority {
        guard authority != .unavailable else { return .unavailable }
        guard let observedAt, now.timeIntervalSince(observedAt) <= Self.freshness else { return .stale }
        return authority
    }

    // A failed reload keeps the last rows visible but never as current.
    func withAuthority(_ authority: Authority) -> V3DeveloperCapacity {
        V3DeveloperCapacity(accountType: accountType, teamIdentifier: teamIdentifier,
            applicableLimit: applicableLimit, limitBasis: limitBasis,
            registeredAppIDs: registeredAppIDs, expiredAppIDs: expiredAppIDs,
            availability: availability, activeAppLimit: activeAppLimit,
            activeAppUsage: activeAppUsage,
            activeAppLimitIncludesExtensions: activeAppLimitIncludesExtensions,
            observedAt: observedAt, authority: authority)
    }

    private init(accountType: String, teamIdentifier: String?, applicableLimit: Int?,
                 limitBasis: String, registeredAppIDs: Int?, expiredAppIDs: Int?,
                 availability: Availability, activeAppLimit: Int?, activeAppUsage: Int?,
                 activeAppLimitIncludesExtensions: Bool, observedAt: Date?,
                 authority: Authority) {
        self.accountType = accountType
        self.teamIdentifier = teamIdentifier
        self.applicableLimit = applicableLimit
        self.limitBasis = limitBasis
        self.registeredAppIDs = registeredAppIDs
        self.expiredAppIDs = expiredAppIDs
        self.availability = availability
        self.activeAppLimit = activeAppLimit
        self.activeAppUsage = activeAppUsage
        self.activeAppLimitIncludesExtensions = activeAppLimitIncludesExtensions
        self.observedAt = observedAt
        self.authority = authority
    }
}

enum V3CloneCapacityDecision: Equatable {
    case sufficientExact
    case possiblySufficient
    case insufficient(required: Int, available: Int)
    case unknown

    var isDefinitelyInsufficient: Bool {
        if case .insufficient = self { return true }
        return false
    }
}

struct V3CloneAppIDPlan: Equatable {
    let mainCandidates: [String]
    let reusableMain: String?
    let extensionIdentifiers: [String]
    let reusableExtensions: [String]
    let missingCount: Int
    let decision: V3CloneCapacityDecision

    var requiredNewMain: Int { reusableMain == nil ? 1 : 0 }
    var requiredNewExtensions: Int { max(0, extensionIdentifiers.count - reusableExtensions.count) }
}

enum LCClonePackaging {
    // LCUtils.archiveIPAWithBundleName copies the app bundle and then removes
    // the entire PlugIns directory before zipping (LCUtils.m). A generated
    // LiveContainer2/3 clone therefore carries the main bundle only, and no
    // extension App ID is required for this packaging route. A contract test
    // ties this fact to the production removal so it cannot silently drift.
    static let generatedCloneExtensionIdentifiers: [String] = []
}

enum V3CloneCapacityPolicy {
    static func plan(mainCandidates: [String], extensionIdentifiers: [String],
                     registeredBundleIDs: [String]?, expiredBundleIDs: Set<String> = [],
                     availability: V3DeveloperCapacity.Availability) -> V3CloneAppIDPlan {
        let candidates = unique(mainCandidates)
        let extensions = unique(extensionIdentifiers)
        guard let registeredBundleIDs else {
            return V3CloneAppIDPlan(mainCandidates: candidates, reusableMain: nil,
                extensionIdentifiers: extensions, reusableExtensions: [],
                missingCount: (candidates.isEmpty ? 0 : 1) + extensions.count,
                decision: .unknown)
        }
        let expired = Set(expiredBundleIDs.map { $0.lowercased() })
        let registered = Dictionary(registeredBundleIDs.map { ($0.lowercased(), $0) },
                                    uniquingKeysWith: { first, _ in first })
        // A registered identifier that is expired is not a legitimate reuse:
        // a new profile may still be refused for it.
        let usable = { (identifier: String) -> String? in
            guard !expired.contains(identifier.lowercased()) else { return nil }
            return registered[identifier.lowercased()]
        }
        let reusableMain = candidates.lazy.compactMap(usable).first
        let reusableExtensions = extensions.compactMap(usable)
        let missing = (reusableMain == nil ? 1 : 0) + extensions.count - reusableExtensions.count
        let decision: V3CloneCapacityDecision
        switch availability {
        case .exact(let available):
            decision = missing <= max(0, available)
                ? .sufficientExact : .insufficient(required: missing, available: max(0, available))
        case .upperBound(let available):
            decision = missing > max(0, available)
                ? .insufficient(required: missing, available: max(0, available)) : .possiblySufficient
        case .unknown:
            decision = .unknown
        }
        return V3CloneAppIDPlan(mainCandidates: candidates, reusableMain: reusableMain,
            extensionIdentifiers: extensions, reusableExtensions: reusableExtensions,
            missingCount: missing, decision: decision)
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

// A read-only clone-install preflight. It never mutates the portal: a
// definitive lack of capacity stops the flow, and unknown capacity offers a
// refresh instead of a fabricated number.
struct V3CloneInstallPreflight: Equatable {
    enum State: Equatable { case ready, unknown, unavailable, blocked }

    let cloneName: String
    let capacity: V3DeveloperCapacity?
    let plan: V3CloneAppIDPlan?
    let state: State

    var blocks: Bool { state == .blocked }
    var offersRefresh: Bool {
        state != .ready || capacity?.authority(at: Date()) != .authoritative
    }

    var summary: String {
        guard let plan, let capacity else {
            return "App ID capacity is unavailable. Refresh the inventory before installing."
        }
        var lines: [String] = []
        let registered = capacity.registeredAppIDs.map(String.init) ?? "unknown"
        let reusable = (plan.reusableMain == nil ? 0 : 1) + plan.reusableExtensions.count
        lines.append("App IDs: \(registered) registered · \(plan.requiredNewMain + plan.requiredNewExtensions) new required · \(reusable) reusable · \(availableText(capacity.availability)) available")
        lines.append("Extensions: \(plan.extensionIdentifiers.count) required")
        if let usage = capacity.activeAppUsage {
            let limit = capacity.activeAppLimit.map(String.init) ?? "not reported"
            lines.append("Active apps: \(usage) of \(limit)")
        }
        switch plan.decision {
        case .insufficient(let required, let available):
            lines.append("Not enough capacity: \(required) new App ID(s) required, at most \(available) available.")
        case .unknown:
            lines.append("Capacity is unknown; Apple's response at install time remains authoritative.")
        case .possiblySufficient:
            if case .upperBound = capacity.availability {
                lines.append("Capacity is an upper bound; Apple's response at install time remains authoritative.")
            }
        case .sufficientExact:
            break
        }
        return lines.joined(separator: "\n")
    }

    private func availableText(_ availability: V3DeveloperCapacity.Availability) -> String {
        switch availability {
        case .exact(let value): return "\(value)"
        case .upperBound(let value): return "up to \(value)"
        case .unknown: return "unknown"
        }
    }
}

enum V3CloneInstallPreflightPolicy {
    static func evaluate(cloneName: String, capacity: V3DeveloperCapacity?,
                         registeredBundleIDs: [String]?, expiredBundleIDs: Set<String> = [],
                         extensionIdentifiers: [String]) -> V3CloneInstallPreflight {
        guard let capacity, let registeredBundleIDs else {
            return V3CloneInstallPreflight(cloneName: cloneName, capacity: capacity, plan: nil,
                                           state: .unavailable)
        }
        let base = "com.kdt.\(cloneName)"
        let mainCandidates = [base] + (capacity.teamIdentifier.map { ["\(base).\($0)"] } ?? [])
        // Extension identities are rebased under the same main prefix by the
        // provisioning pipeline. The clone packaging route embeds none, so
        // this stays empty for LiveContainer2/3; the list is a parameter so a
        // full IPA install is never assumed to have zero.
        let plan = V3CloneCapacityPolicy.plan(mainCandidates: mainCandidates,
            extensionIdentifiers: extensionIdentifiers, registeredBundleIDs: registeredBundleIDs,
            expiredBundleIDs: expiredBundleIDs, availability: capacity.availability)
        let state: V3CloneInstallPreflight.State
        switch plan.decision {
        case .insufficient: state = .blocked
        case .unknown: state = .unknown
        case .sufficientExact, .possiblySufficient: state = capacity.authority(at: Date()) == .authoritative ? .ready : .unknown
        }
        return V3CloneInstallPreflight(cloneName: cloneName, capacity: capacity, plan: plan, state: state)
    }
}
