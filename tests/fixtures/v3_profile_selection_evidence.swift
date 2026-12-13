import Foundation

// Executable contract cases. Compiled together with the selection policy
// extracted from SideStoreSupport/SideStore.swift; no pipeline or device IO.

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

// `expected` is the expected key set size, `actual` is the installed entry
// multiset size, `matched` is the intersection, `missing`/`unexpected` are the
// two set differences and `duplicated` counts repeated actual entries.
func evidence(expected: Int = 3, actual: Int = 2, matched: Int = 2, missing: Int = 1,
              unexpected: Int = 0, duplicated: Int = 0,
              identity: String = "duplicateTarget",
              cached: String = "2026-12-17T00:00:00Z",
              authoritative: String = "2026-12-10T00:00:00Z",
              source: String = "mixed", at: String = "2026-12-11T12:00:00Z",
              certificate: String = "valid", preservation: String = "notApplicable") -> String {
    "ps1|expected=\(expected)|actual=\(actual)|matched=\(matched)|missing=\(missing)|unexpected=\(unexpected)|duplicated=\(duplicated)|identity=\(identity)|cached=\(cached)|authoritative=\(authoritative)|source=\(source)|at=\(at)|certificate=\(certificate)|preservation=\(preservation)"
}

// Every named invariant maps to exactly one identity token and parses.
let invariantCases: [(V3ProfileSelectionInvariant, String)] = [
    (.duplicateTargetExtensionKey, evidence()),
    (.installedExtensionMismatch, evidence(expected: 2, actual: 3, matched: 2, missing: 0,
                                           unexpected: 1, duplicated: 0, identity: "unexpectedInstalled")),
    (.installedExtensionKeyMissing, evidence(expected: 3, actual: 2, matched: 0, missing: 3,
                                            unexpected: 0, duplicated: 0, identity: "unexpectedInstalled")),
    (.installedExtensionSignedIDMismatch, evidence(expected: 3, actual: 3, matched: 3, missing: 0,
                                                  unexpected: 0, duplicated: 0, identity: "unexpectedInstalled")),
    (.installedExtensionDuplicate, evidence(expected: 3, actual: 4, matched: 3, missing: 0,
                                           unexpected: 0, duplicated: 1, identity: "unexpectedInstalled")),
    (.missingTargetExtension, evidence(expected: 3, actual: 3, matched: 3, missing: 0,
                                      unexpected: 0, duplicated: 0, identity: "missingTarget")),
    (.duplicateExtensionProfile, evidence(expected: 3, actual: 2, matched: 2, missing: 1,
                                         unexpected: 0, duplicated: 0, identity: "duplicateProfile")),
    (.profileInventoryMismatch, evidence(expected: 3, actual: 4, matched: 3, missing: 0,
                                        unexpected: 1, duplicated: 0, identity: "inventoryMismatch")),
]
for (invariant, wire) in invariantCases {
    guard let parsed = V3ProfileSelectionEvidence(wire) else {
        preconditionFailure("did not parse \(invariant.rawValue)")
    }
    expect(parsed.isConsistent(withRejection: invariant.rawValue), "\(invariant.rawValue) identity mapping")
    expect(parsed.isConsistent(withRejection: nil) == (parsed.identity == .matched),
        "\(invariant.rawValue) orphan mapping")
}
expect(V3ProfileSelectionInvariant.missingTargetExtension.isReachable == false, "missing-target unreachable")
expect(V3ProfileSelectionInvariant.duplicateExtensionProfile.isReachable == false, "duplicate-profile unreachable")
expect(V3ProfileSelectionInvariant.duplicateTargetExtensionKey.isReachable, "duplicate-target reachable")
expect(V3ProfileSelectionInvariant.installedExtensionMismatch.isReachable, "installed-mismatch reachable")
expect(V3ProfileSelectionInvariant.installedExtensionKeyMissing.isReachable, "installed-key-missing reachable")
expect(V3ProfileSelectionInvariant.installedExtensionSignedIDMismatch.isReachable, "installed-signed-id-mismatch reachable")
expect(V3ProfileSelectionInvariant.installedExtensionDuplicate.isReachable, "installed-duplicate reachable")
expect(V3ProfileSelectionInvariant.profileInventoryMismatch.isReachable, "inventory-mismatch reachable")

// The three installed-extension conditions are distinct finite tokens with
// distinct user-facing explanations. They all remain the same identity class.
let installedConditions: [V3ProfileSelectionInvariant] = [
    .installedExtensionKeyMissing, .installedExtensionSignedIDMismatch, .installedExtensionDuplicate,
]
expect(Set(installedConditions.map { $0.rawValue }).count == 3, "installed tokens distinct")
expect(Set(installedConditions.map { $0.explanation }).count == 3, "installed explanations distinct")
expect(installedConditions.allSatisfy { $0.identity == .unexpectedInstalled }, "installed identity class")

// A genuine set difference with equal expected/actual counts. The old
// count-derived contract forced missing = max(0, expected - actual) = 0 here.
let equalCounts = V3ProfileSelectionEvidence(evidence(
    expected: 5, actual: 5, matched: 4, missing: 1, unexpected: 0, duplicated: 1,
    identity: "unexpectedInstalled"))!
expect(equalCounts.missing == 1, "equal-count set difference preserved")
expect(equalCounts.missing != max(0, equalCounts.expected - equalCounts.actual),
    "set difference is not a count difference")
expect(equalCounts.duplicated == 1, "duplicate entries preserved")
expect(equalCounts.isConsistent(withRejection: "installedExtensionKeyMissing"), "set difference supports missing key")
expect(equalCounts.isConsistent(withRejection: "installedExtensionDuplicate"), "set difference supports duplicate")

// Each installed condition accepts evidence shaped by that condition.
let keyMissing = V3ProfileSelectionEvidence(invariantCases[2].1)!
let signedMismatch = V3ProfileSelectionEvidence(invariantCases[3].1)!
let duplicateInstalled = V3ProfileSelectionEvidence(invariantCases[4].1)!
expect(keyMissing.isConsistent(withRejection: "installedExtensionKeyMissing"), "key missing evidence")
expect(!keyMissing.isConsistent(withRejection: "installedExtensionSignedIDMismatch"), "key missing not signed")
expect(!keyMissing.isConsistent(withRejection: "installedExtensionDuplicate"), "key missing not duplicate")
expect(signedMismatch.isConsistent(withRejection: "installedExtensionSignedIDMismatch"), "signed mismatch evidence")
expect(!signedMismatch.isConsistent(withRejection: "installedExtensionKeyMissing"), "signed mismatch not missing")
expect(!signedMismatch.isConsistent(withRejection: "installedExtensionDuplicate"), "signed mismatch not duplicate")
expect(duplicateInstalled.isConsistent(withRejection: "installedExtensionDuplicate"), "duplicate evidence")
expect(!duplicateInstalled.isConsistent(withRejection: "installedExtensionKeyMissing"), "duplicate not missing")

// An inventory mismatch always has extra supplied keys because allowedKeys is
// a subset of the supplied keys. The parser still accepts an equal-count row.
let swappedInventory = V3ProfileSelectionEvidence(evidence(
    expected: 3, actual: 3, matched: 3, missing: 0, unexpected: 0, duplicated: 0,
    identity: "inventoryMismatch"))!
expect(V3ProfileSelectionInvariant.profileInventoryMismatch.countDeltaIsSufficient,
    "inventory mismatch count delta is sufficient")
expect(!V3ProfileSelectionInvariant.installedExtensionMismatch.countDeltaIsSufficient,
    "installed mismatch counts are not sufficient")
expect(!V3ProfileSelectionInvariant.installedExtensionKeyMissing.countDeltaIsSufficient,
    "installed key missing counts are not sufficient")
expect(!V3ProfileSelectionInvariant.installedExtensionSignedIDMismatch.countDeltaIsSufficient,
    "installed signed mismatch counts are not sufficient")
expect(!V3ProfileSelectionInvariant.installedExtensionDuplicate.countDeltaIsSufficient,
    "installed duplicate counts are not sufficient")

// An identity token from another invariant is not proof for this rejection.
let duplicateTarget = V3ProfileSelectionEvidence(evidence())!
expect(!duplicateTarget.isConsistent(withRejection: "profileInventoryMismatch"),
    "wrong identity for rejection must be rejected")
expect(!duplicateTarget.isConsistent(withRejection: "notAnInvariant"), "unknown rejection")

// Matched identity is only plausible with equal sets and no duplicates.
let matched = V3ProfileSelectionEvidence(evidence(
    expected: 1, actual: 1, matched: 1, missing: 0, unexpected: 0, duplicated: 0,
    identity: "matched", cached: "unavailable", source: "readback"))!
expect(matched.isConsistent(withRejection: nil) && matched.isPlausibleMatch, "matched identity")
expect(!V3ProfileSelectionEvidence(evidence(
    expected: 2, actual: 1, matched: 1, missing: 1, unexpected: 0, duplicated: 0,
    identity: "matched"))!.isPlausibleMatch, "matched identity with counts")
expect(!V3ProfileSelectionEvidence(evidence(
    expected: 1, actual: 2, matched: 1, missing: 0, unexpected: 0, duplicated: 1,
    identity: "matched"))!.isPlausibleMatch, "matched identity with duplicates")

// Bounded shape: exact field order, unique fields, canonical UTC dates,
// consistent set arithmetic and source.
let invalid = [
    evidence(matched: 4),
    evidence(duplicated: 3),
    evidence(expected: 5, actual: 5, matched: 5, missing: 1, unexpected: 0, duplicated: 0),
    evidence(expected: 3, actual: 2, matched: 3, missing: 0, unexpected: 0, duplicated: 0),
    evidence().replacingOccurrences(of: "expected=3", with: "expected=03"),
    evidence().replacingOccurrences(of: "expected=3|actual=2", with: "actual=2|expected=3"),
    "ps1|expected=5|actual=5|missing=0|unexpected=0|identity=unexpectedInstalled|cached=2026-12-17T00:00:00Z|authoritative=unavailable|source=cachedOnly|at=2026-12-11T12:00:00Z|certificate=valid|preservation=notApplicable",
    evidence(cached: "2026-12-17T00:00:00+00:00"),
    evidence(cached: "2026-12-17"),
    evidence(at: "not-a-date"),
    evidence(authoritative: "unavailable", source: "readback"),
    evidence(source: "cachedOnly"),
    evidence(identity: "somethingElse"),
    evidence(certificate: "revoked"),
    evidence(preservation: "authorizationPreserved"),
    evidence() + "|extra=1",
    evidence(expected: 1025, actual: 1025, matched: 1025, missing: 0, unexpected: 0, duplicated: 0),
    String(repeating: "a", count: 321),
]
for (index, wire) in invalid.enumerated() {
    expect(V3ProfileSelectionEvidence(wire) == nil, "invalid evidence accepted at index \(index)")
}

// `unavailable` is the only non-date sentinel, and it must agree with the
// declared source.
let unavailableCached = V3ProfileSelectionEvidence(evidence(
    cached: "unavailable", source: "readback"))!
expect(unavailableCached.cached == nil && unavailableCached.authoritative != nil, "unavailable cached sentinel")
let unavailableAuthoritative = V3ProfileSelectionEvidence(evidence(
    authoritative: "unavailable", source: "cachedOnly"))!
expect(unavailableAuthoritative.cached != nil && unavailableAuthoritative.authoritative == nil,
    "unavailable authoritative sentinel")

print("PROFILE_SELECTION_EVIDENCE_PASS")
