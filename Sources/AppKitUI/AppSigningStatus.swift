import Foundation
import Security
import UIModel

enum AppSigningStatus: Equatable {
    case stable(teamIdentifier: String)
    /// Signed by a certificate without a team identifier, which in practice
    /// means the self-signed identity from scripts/create-local-signing-identity.sh.
    /// Its designated requirement names the certificate, so it is stable across
    /// rebuilds and an Accessibility grant survives them.
    case locallySigned
    case adHoc
    case unknown

    static func classify(
        flags: UInt32, teamIdentifier: String?,
        certificateCount: Int
    ) -> AppSigningStatus {
        let normalizedTeam = teamIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalizedTeam, !normalizedTeam.isEmpty {
            return .stable(teamIdentifier: normalizedTeam)
        }

        // CS_ADHOC is defined by the Security framework as bit 0x0002. It wins
        // over any certificate count: an ad-hoc signature is the unstable case
        // regardless of what else is reported.
        if flags & 0x0002 != 0 { return .adHoc }
        return certificateCount > 0 ? .locallySigned : .unknown
    }

    /// The content-free value the diagnostics view renders. UIModel must stay
    /// free of Security and AppKit, so the mapping happens here.
    var displayValue: SigningStatusValue {
        switch self {
        case .stable(let teamIdentifier): return .team(teamIdentifier)
        case .locallySigned: return .locallySigned
        case .adHoc: return .adHoc
        case .unknown: return .unknown
        }
    }
}

enum AppSigningInspector {
    static func inspect(bundleURL: URL = Bundle.main.bundleURL) -> AppSigningStatus {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
            let staticCode
        else {
            return .unknown
        }

        var signingInformation: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &signingInformation) == errSecSuccess,
            let dictionary = signingInformation as? [String: Any]
        else {
            return .unknown
        }

        let codeFlags = (dictionary[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let teamIdentifier = dictionary[kSecCodeInfoTeamIdentifier as String] as? String
        let certificates = (dictionary[kSecCodeInfoCertificates as String] as? [Any])?.count ?? 0
        return AppSigningStatus.classify(
            flags: codeFlags, teamIdentifier: teamIdentifier,
            certificateCount: certificates)
    }
}
