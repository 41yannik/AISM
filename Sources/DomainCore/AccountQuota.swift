import Foundation

/// One amount of money exactly as the provider reported it.
public struct AccountMoney: Equatable, Sendable {
    public let amount: Double
    /// ISO currency code as reported (`USD`, `CNY`).
    public let currency: String

    public init?(amount: Double, currency: String) {
        let code = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard amount.isFinite, code.count == 3,
            code.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) })
        else { return nil }
        self.amount = amount
        self.currency = code
    }
}

/// What a provider reported about an account's remaining allowance. Values
/// are passed through; nothing here is estimated or derived.
public enum AccountQuotaReading: Equatable, Sendable {
    /// Subscription windows (Claude, Codex).
    case windows([UsageWindow])
    /// OpenCode Go plan windows (`GET https://opencode.ai/inference/go/v1/usage`):
    /// 5h rolling, 7d weekly, and paid billing-cycle monthly usage.
    case goPlanWindows(
        rolling: UsageWindow, weekly: UsageWindow,
        monthlyUsedPercent: Int, monthlyResetsAt: Date)
    /// Prepaid balance, possibly in several currencies (DeepSeek, Kimi).
    case balance([AccountMoney])
    /// A spending cap on a key (OpenRouter). `limit` nil means no cap is set.
    /// `used` is consumption of this cap when the provider named that figure.
    /// Nil means the provider did not report it. It is never derived.
    case creditLimit(
        limit: Double?, remaining: Double?, used: Double?, currency: String,
        resetPeriod: CreditResetPeriod?)
    /// Organization-wide API spend for one period (Anthropic, OpenAI): the
    /// provider's own daily amounts, added in their one currency. `from`
    /// and `to` bound the period as asked (ADR-021 amendment, P4).
    case organizationSpend(amount: AccountMoney, from: Date, to: Date)
    /// Credits of the whole account as the router reports them (OpenRouter):
    /// what was bought and what was used.
    case organizationCredits(purchased: AccountMoney, used: AccountMoney)
    /// The prepaid balance of the whole team (xAI).
    case organizationPrepaidBalance(AccountMoney)
}

public enum CreditResetPeriod: String, Equatable, Sendable {
    case daily, weekly, monthly
}

/// Whether the account is connected, as far as AISM can tell without
/// touching another application's credentials.
public enum AccountSignInState: Equatable, Sendable {
    /// Not checked yet.
    case unknown
    case signedOut
    /// Confirmed by the provider's own status command. `plan` is a mapped,
    /// fixed label (e.g. "Max"), never raw provider text.
    case signedIn(plan: String?)
    /// The client's credential file exists. Not a verified login.
    case credentialFound
    /// An API key is stored in AISM's Keychain item.
    case keyStored
    /// The provider's CLI is not installed, so it cannot sign in.
    case clientMissing
    /// The status command ran but gave no usable answer (no launch, timeout,
    /// unknown wording). Neither signed in nor out: rule 1, never a guess.
    case checkFailed
    /// No AISM key, but the credential file of a login the provider has
    /// discontinued still exists (Qwen OAuth). Not a sign-in and never
    /// verified: the file is named, not counted.
    case legacyCredentialFound
    /// AISM's key item exists, but the Keychain did not hand it over
    /// without asking ("Zugriff nicht erlaubt"), typically after a rebuild
    /// changed the app's code identity. Neither signed in nor out, and never
    /// "no key": only the explicit authorization action may ask (plan P2).
    case keyInaccessible
    /// The client signs in only inside its own TUI and documents no status
    /// command or credential file (ADR-021 amended decision 1): AISM cannot
    /// tell. Neither signed in nor out.
    case notCheckable
}

/// The state of the key method of one account, kept apart from the sign-in
/// method (ADR-021 amendment 2026-10-09, A1): whether AISM's own Keychain
/// item holds a key. Whether the key was accepted is the quota's business
/// (`.current` accepts, `.unauthorized` rejects) and only exists for a
/// `verifiedBy` key.
public enum AccountKeyState: Equatable, Sendable {
    /// No key stored, or not read yet.
    case none
    /// AISM's key item holds a key.
    case stored
    /// The item exists but the Keychain did not hand it over without
    /// asking; only the explicit authorization action may ask (plan P2).
    case inaccessible
    /// The Keychain read failed for another reason: a completed error,
    /// never "no key".
    case readFailed
}

/// The state of the opt-in organization method of one account, kept apart
/// from the default method's `AccountQuotaState`: an admin key that is
/// rejected or lacks permission never changes the account's own sign-in.
public enum AccountOrganizationState: Equatable, Sendable {
    case loading
    case current(AccountQuotaReading, observedAt: Date)
    /// The provider rejected the key (401).
    case unauthorized
    /// The provider knows the key but it may not read this figure (403):
    /// the wrong key type or a missing permission.
    case forbidden
    case failed
    /// The admin key (or xAI's team id) exists but could not be read
    /// without asking: the method is still there, its figure was not read.
    case inaccessible
}

/// The limit state shown for one account.
public enum AccountQuotaState: Equatable, Sendable {
    /// Not signed in: "nicht verfügbar".
    case notConnected
    /// Signed in, but the provider documents no source AISM may use.
    case notProvided
    case loading
    /// A fresh provider value.
    case current(AccountQuotaReading, observedAt: Date)
    /// Signed in, but no fresh value exists (e.g. no recent session).
    case noRecentValue
    /// The provider rejected the key.
    case unauthorized
    /// 403: the key is valid or known, but not entitled to read this quota.
    case forbidden
    /// The provider answered, and said the balance is not available. The
    /// numbers in that body are not shown.
    case unavailable
    /// The request failed; no value is shown rather than an old one.
    case failed
}

public extension AccountSignInState {
    var isConnected: Bool {
        switch self {
        case .signedIn, .credentialFound, .keyStored: return true
        case .unknown, .signedOut, .clientMissing, .checkFailed, .legacyCredentialFound,
            .keyInaccessible, .notCheckable:
            return false
        }
    }
}
