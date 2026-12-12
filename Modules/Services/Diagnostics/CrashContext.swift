import Foundation
import os

/// Thin, thread-safe wrapper over `os.Logger` and `DiagnosticLog` for
/// breadcrumbs, persistent context keys, and non-fatals.
enum CrashContext {
    private static let log = Logger(subsystem: "com.yuedu.app", category: "CrashContext")

    /// A random id for this install, kept across launches.
    static var installID: String {
        let key = "yd_diagnostics_install_id"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    static func identifyInstall() {
        _ = installID
    }

    static func breadcrumb(_ message: String) {
        log.debug("🍞 \(message, privacy: .public)")
        DiagnosticLog.shared.record(severity: .info, category: .general, message: "🍞 \(message)")
    }

    static func setKey(_ key: String, _ value: String) {}
    static func setKey(_ key: String, _ value: Int) {}
    static func setKey(_ key: String, _ value: Bool) {}

    static func recordNonFatal(
        domain: String,
        code: Int = 0,
        message: String,
        extra: [String: String] = [:]
    ) {
        log.error("⚠️ non-fatal [\(domain, privacy: .public)] \(message, privacy: .public)")
        DiagnosticLog.shared.record(
            severity: .error,
            category: .general,
            message: "⚠️ non-fatal [\(domain)#\(code)] \(message)",
            detail: extra.isEmpty ? nil : extra.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "\n")
        )
    }

    static func recordMetricKitDiagnostic(
        kind: String,
        reason: String,
        frames: [MetricKitCallStack.Frame],
        extra: [String: String]
    ) {
        log.error("⚠️ MetricKit \(kind, privacy: .public) recorded: \(reason, privacy: .public)")
    }

    static func recordActivityIssue(name: String, reason: String, activities: [String]) {
        log.error("⚠️ \(name, privacy: .public): \(reason, privacy: .public)")
    }
}
