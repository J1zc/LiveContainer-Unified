"""Host-side install-evidence wire contract.

Source checks always run. The pure parser is compiled and executed only when a
Swift compiler is available; a missing toolchain is a skip, never a pass. No
device, transport, installation or provisioning action is performed here.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SUPPORT = ROOT / "SideStoreSupport/SideStore.swift"
UI = ROOT / "LiveContainerSwiftUI/Views/V3UnifiedShell.swift"
SWIFTC = shutil.which("swiftc")


def declaration(source, signature):
    start = source.index(signature)
    end = source.index("{", start) + 1
    depth = 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


CASES = r'''
func check(_ condition: Bool, _ name: String) { precondition(condition, name) }
var executed = 0
func pass(_ name: String) { executed += 1; _ = name }

let valid = "v1|o=pipeline|b=transport|a=no|d=no|k=no|v=unknown|r=notRequired|x=checkConnection"
let parsed = V3InstallEvidence(encoded: valid)!
check(parsed.origin == .pipeline && parsed.boundary == "transport" &&
      parsed.retry == .notRequired && parsed.recovery == .checkConnection, "baseline")
check(parsed.encoded == valid, "canonical roundtrip")
check(parsed.technicalDetails.contains("install_origin=pipeline") &&
      parsed.technicalDetails.contains("install_boundary=transport") &&
      parsed.technicalDetails.contains("install_stage=pre_dispatch") &&
      parsed.technicalDetails.contains("mutation_dispatched=no") &&
      parsed.technicalDetails.contains("retry_safe=not_required"), "export")
pass("baseline")

let blocked = V3InstallEvidence(encoded:
    "v1|o=pipeline|b=installationDispatch|a=yes|d=yes|k=no|v=unknown|r=blocked|x=reconcileDevice")!
check(blocked.retry == .blocked && blocked.technicalDetails.contains("install_stage=post_dispatch") &&
      blocked.technicalDetails.contains("mutation_acknowledged=no") &&
      blocked.technicalDetails.contains("retry_safe=no"), "blocked")
pass("blocked")

// A missing observation is "unknown", never "no".
let unknown = V3InstallEvidence(encoded:
    "v1|o=pipeline|b=unknown|a=unknown|d=unknown|k=unknown|v=unknown|r=unknown|x=reconcileDevice")!
check(unknown.technicalDetails.contains("mutation_dispatched=unknown"), "unknown is not absence")
pass("unknown")

// A preparation failure is distinct from an in-pipeline one.
let preparation = V3InstallEvidence(encoded:
    "v1|o=preparation|b=unknown|a=no|d=no|k=no|v=unknown|r=notRequired|x=reloadStatus")!
check(preparation.origin == .preparation &&
      preparation.technicalDetails.contains("install_origin=preparation"), "preparation origin")
pass("preparation")

let rejected = [
    "",
    "v0|o=pipeline|b=transport|a=no|d=no|k=no|v=unknown|r=notRequired|x=checkConnection",
    "v1|b=transport|a=no|d=no|k=no|v=unknown|r=notRequired|x=checkConnection",
    "v1|o=pipeline|b=transport|a=no|d=no|k=no|v=unknown|r=notRequired",
    "v1|o=pipeline|b=transport|a=no|d=no|k=no|v=unknown|r=notRequired|x=checkConnection|z=extra",
    "v1|o=pipeline|b=transport|a=no|d=no|k=no|v=unknown|r=notRequired|x=checkConnection|b=signing",
    "v1|o=pipeline|b=elsewhere|a=no|d=no|k=no|v=unknown|r=notRequired|x=checkConnection",
    "v1|o=nowhere|b=transport|a=no|d=no|k=no|v=unknown|r=notRequired|x=checkConnection",
    "v1|o=pipeline|b=transport|a=maybe|d=no|k=no|v=unknown|r=notRequired|x=checkConnection",
    "v1|o=pipeline|b=installationDispatch|a=no|d=no|k=yes|v=unknown|r=blocked|x=reconcileDevice",
    "v1|o=pipeline|b=installationDispatch|a=no|d=yes|k=no|v=unknown|r=blocked|x=reconcileDevice",
    "v1|o=pipeline|b=installationDispatch|a=yes|d=yes|k=no|v=yes|r=blocked|x=reconcileDevice",
    "v1|o=pipeline|b=transport|a=yes|d=yes|k=no|v=unknown|r=notRequired|x=checkConnection",
    String(repeating: "v1|", count: 80)
]
for (index, record) in rejected.enumerated() {
    check(V3InstallEvidence(encoded: record) == nil, "rejected \(index)")
}
pass("rejected")

print("HOST_INSTALL_EVIDENCE_PASS cases=\(executed)")
'''


def fixture_source():
    support = SUPPORT.read_text()
    return "\n".join([
        "import Foundation",
        declaration(support, 'public enum V3InstallRetryDisposition: String, CaseIterable {'),
        declaration(support, 'public enum V3InstallOrigin: String, CaseIterable {'),
        declaration(support, 'public enum V3InstallRecoveryAction: String, CaseIterable {'),
        declaration(support, 'public struct V3InstallEvidence: Equatable {'),
        CASES,
    ])


class HostInstallEvidenceContract(unittest.TestCase):
    def test_service_evidence_is_allowlisted_and_parsed(self):
        support = SUPPORT.read_text()
        self.assertIn('result["installContext"] = installContext.encoded', support)
        self.assertIn('"signingContext", "installContext"]', support)
        self.assertIn('installContext = V3InstallEvidence(encoded: encoded)', support)
        self.assertIn('guard let encoded = raw as? String else { return nil }', support)
        self.assertIn('if let installEvidence { return installEvidence.retry != .notRequired }', support)

    def test_every_boundary_token_is_known(self):
        support = SUPPORT.read_text()
        evidence = declaration(support, 'public struct V3InstallEvidence: Equatable {')
        for token in ['"packaging"', '"provisioning"', '"signing"', '"transport"',
                      '"installationDispatch"', '"acknowledgment"', '"verification"', '"reconciliation"']:
            self.assertIn(token, evidence)
        recovery = declaration(support, 'public enum V3InstallRecoveryAction: String, CaseIterable {')
        for token in ['rebuildPackage', 'reviewProvisioning', 'reviewSigning',
                      'checkConnection', 'reconcileDevice', 'reloadStatus']:
            self.assertIn(token, recovery)

    def test_presentation_and_policy_consume_the_record(self):
        for path in (SUPPORT, UI):
            source = path.read_text()
            details = declaration(source, 'struct V3OperationFailureDetails {')
            self.assertIn('installContext = failure.installContext', details)
            self.assertIn('installEvidence: installContext', details)
            policy = declaration(source, 'enum V3MutationReconciliationPolicy {')
            self.assertIn('installEvidence: V3InstallEvidence? = nil', policy)
            self.assertIn('return installEvidence.retry != .notRequired', policy)

    def test_parser_executes(self):
        if SWIFTC is None:
            if os.environ.get('REQUIRE_INSTALL_EVIDENCE_TESTS') == '1':
                self.fail('Swift compiler required; host install evidence fixture NOT RUN')
            self.skipTest('swiftc unavailable; host install evidence fixture runs in macOS CI')
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary)
            source = path / 'main.swift'
            source.write_text(fixture_source())
            binary = path / 'host-install-evidence'
            compiled = subprocess.run([SWIFTC, str(source), '-o', str(binary)],
                                      capture_output=True, text=True, timeout=180)
            self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('HOST_INSTALL_EVIDENCE_PASS cases=', result.stdout)


if __name__ == '__main__':
    unittest.main(verbosity=2)
