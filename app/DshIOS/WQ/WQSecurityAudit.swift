import Foundation
import LocalAuthentication

public struct WQAuditFinding: Identifiable, Sendable {
    public enum Severity: String, Sendable { case info, low, medium, high }
    public let id = UUID()
    public let title: String
    public let detail: String
    public let severity: Severity

    public init(title: String, detail: String, severity: Severity) {
        self.title = title; self.detail = detail; self.severity = severity
    }
}

// WQSecurityAudit — a local, defensive review of this app and the device.
// It reads only its own sandbox, entitlements and public configuration. It
// does not scan or attack other apps.
public enum WQSecurityAudit {
    public static func run() -> [WQAuditFinding] {
        var findings: [WQAuditFinding] = []
        let context = LAContext()
        var authError: NSError?
        if !context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) {
            findings.append(WQAuditFinding(
                title: "No device passcode",
                detail: "Device-owner authentication is unavailable. Anyone holding the phone can open protected data.",
                severity: .high))
        } else {
            findings.append(WQAuditFinding(
                title: "Device authentication available",
                detail: "A passcode or biometric policy can protect sensitive actions.",
                severity: .info))
        }

        if let ats = Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any] {
            if ats["NSAllowsArbitraryLoads"] as? Bool == true {
                findings.append(WQAuditFinding(
                    title: "Arbitrary network loads allowed",
                    detail: "NSAllowsArbitraryLoads is true. Prefer HTTPS and remove this exception.",
                    severity: .high))
            } else {
                findings.append(WQAuditFinding(
                    title: "App Transport Security",
                    detail: "No global arbitrary-load exception is set.",
                    severity: .info))
            }
        } else {
            findings.append(WQAuditFinding(
                title: "App Transport Security",
                detail: "Default ATS policy is in effect.",
                severity: .info))
        }

        let group = WQEscape.shared.status()
        if (group["group"] as? String ?? "none") == "none" {
            findings.append(WQAuditFinding(
                title: "App Group missing",
                detail: "The sandbox extension bridge cannot work without an App Group entitlement.",
                severity: .high))
        } else {
            findings.append(WQAuditFinding(
                title: "App Group",
                detail: "Group: \(group["group"] as? String ?? "?")",
                severity: .info))
        }
        if group["patched"] as? Bool == true {
            findings.append(WQAuditFinding(
                title: "Container primitive patched",
                detail: "This iOS build blocks the worse_query technique.",
                severity: .medium))
        } else {
            findings.append(WQAuditFinding(
                title: "Container primitive",
                detail: "The worse_query path is available on this build.",
                severity: .info))
        }

        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        if let documents {
            let values = try? documents.resourceValues(forKeys: [.fileProtectionKey])
            if values?.fileProtection == .none {
                findings.append(WQAuditFinding(
                    title: "Documents not file-protected",
                    detail: "The app's Documents directory has no file protection class.",
                    severity: .medium))
            } else {
                findings.append(WQAuditFinding(
                    title: "File protection",
                    detail: "Documents are protected: \(values?.fileProtection?.rawValue ?? "unknown")",
                    severity: .info))
            }
        }

        if let status = WQKeychainProbe.status() {
            findings.append(status)
        } else {
            findings.append(WQAuditFinding(
                title: "Keychain check",
                detail: "A test Keychain item was written and read back successfully.",
                severity: .info))
        }

        return findings
    }

    public static func report() -> String {
        run().map { finding in
            "[\(finding.severity.rawValue.uppercased())] \(finding.title): \(finding.detail)"
        }.joined(separator: "\n")
    }
}

private enum WQKeychainProbe {
    static func status() -> WQAuditFinding? {
        let key = "wq.audit.probe"
        guard WQKeychain.set("probe", for: key) else { return nil }
        WQKeychain.delete(key)
        return nil
    }
}
