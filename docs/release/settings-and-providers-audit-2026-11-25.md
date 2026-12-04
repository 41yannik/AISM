# Settings, Provider Auth Prerequisites & Usage Overview Audit (2026-11-25)

## Summary

Audit and follow-up fixes on `main` after `0c2e76c5` (Paket-Fingerprint `f9142663cd733ec7698b8d4dc6e78427a8d075ea36cb97e39e0e8450527cf03a`):

1. **Settings window geometry tightened:** default `680 x 500` (was `820 x 600`), minimum `640 x 460` (was `720 x 480`), sidebar `160 / 172 / 190 pt` (was `210 / 220 / 250 pt`, ~1:3 sidebar-to-detail ratio). Autosave key bumped to `AISMSettingsWindow.v2` so previously saved oversized frames (e.g. `930 x 559`) reset to the compact default.
2. **Usage Overview ("Nutzungslimits"):** uncheckable CLI accounts (`.notCheckable`, e.g. Qwen) without any quota or organization reading are now hidden instead of rendering an empty card. Failed checks (`.checkFailed`) and accounts with real readings keep their cards.
3. **Providers Settings ("Anbieter"):** all catalog accounts stay directly visible in "Nicht angemeldet" even when their CLI is not installed yet (never hidden behind the collapsed "Nicht installiert" disclosure). Missing `.backgroundCLI` binaries render `"Details"` (opening `ProviderDetailSheet`) instead of an inactive `"Anmelden"` button.
4. **Full Settings control inventory:** all 5 tabs (`Allgemein`, `Anbieter` + `ProviderDetailSheet`, `Berechtigungen`, `Datenschutz`, `Über AISM`) audited; every interactive control is wired to real state/actions with zero dead controls.

## Provider Authentication & Pre-Installation Matrix

| Provider | Sign-in method in AISM | Pre-installation required on Mac? | API key / Admin key without CLI? | Documented quota source |
| --- | --- | --- | --- | --- |
| **OpenRouter** | Browser OAuth PKCE (`openrouter.ai/auth`) | **None** (browser only) | Yes (verified API key + management key) | `/api/v1/key`, `/api/v1/credits` |
| **DeepSeek** | Browser key page (`platform.deepseek.com/api_keys`) | **None** (browser only) | Yes (verified API key) | `/user/balance` |
| **Z.ai (GLM)** | Browser guide (`docs.z.ai/devpack/quick-start`) | **None** (browser only) | Yes (stored only) | None |
| **Kimi (Moonshot)** | Terminal CLI (`kimi`, `/login`) or API key page | Only for CLI OAuth (`kimi`); **none** for Moonshot API key | Yes (verified Moonshot balance key) | Moonshot `/users/me/balance` |
| **Grok (xAI)** | Background CLI (`grok login --oauth`) | `grok` CLI for OAuth sign-in | Yes (stored API key + xAI Team Prepaid Balance admin key) | Opt-in xAI org balance only |
| **Meta Muse** | Terminal CLI (`muse login`, device code) | `muse` CLI | Stored API key only | `muse usage --json` |
| **Qwen** | Terminal CLI (`qwen`, `/auth`) | `qwen` CLI | Stored API key only | None |
| **Mistral** | Terminal CLI (`vibe --setup`) or key page | `vibe` CLI for CLI setup | Stored API key only (`console.mistral.ai/api-keys`) | None |
| **Claude** | Background CLI (`claude auth login`) | `claude` CLI | Stored API key + Anthropic org cost report admin key | Claude status-line / `get_usage` |
| **Codex** | Background CLI (`codex login`) | `codex` CLI | Key handed to Codex CLI + OpenAI org costs admin key | Codex app-server / rollout |
| **Antigravity** | Terminal CLI (`agy acp --login`) | `agy` CLI | Stored API key only | `agy -p "/usage"` + status-line |
| **Cursor** | Background CLI (`cursor-agent login`) | `cursor-agent` CLI | Stored API key + Enterprise Team Spend admin key | Opt-in Cursor Team Spend |
| **OpenCode** | Terminal CLI (`opencode auth login`) | `opencode` CLI | Stored API key only | None |
| **Kilo Code** | Terminal CLI (`kilo`, `/connect`) | `kilo` CLI | Stored API key only | None |
| **Xiaomi MiMo** | Background CLI (`mimo providers login --provider xiaomi`) | `mimo` CLI | Stored API key only | None |

### Why extra accounts appeared on the owner's Mac (2026-11-25)

- **Qwen:** `qwen` CLI is installed (`~/.npm-global/bin/qwen`) and `.notCheckable`; fixed so `.notCheckable` without readings is hidden from Usage Overview.
- **Grok, Meta Muse, OpenCode:** local CLI credential files actually exist on this Mac (`~/.grok/auth.json`, `~/.config/muse/auth.json`, `~/.local/share/opencode/auth.json`, configured for DevKit peers), so AISM truthfully reports them as signed in. Signing out via their CLIs removes them from Usage Overview.
- **DeepSeek, OpenRouter:** Keychain items exist from earlier ad-hoc builds and became `.keyInaccessible` after switching to `"AISM Local Signing"`. Choosing "Zugriff erlauben ..." or removing the key in Settings -> Anbieter resolves both.

## Settings Control Audit & Test Log

All 5 settings tabs (`Sources/AppKitUI/SettingsPages.swift`, wired in `Sources/AppKitUI/AppDelegate.swift:1778-1807`) were audited line-by-line and verified by `SettingsControlInventoryTests` and `ViewStateMatrixTests`:

| Tab | Controls audited | Wiring & effects verified |
| --- | --- | --- |
| **Allgemein** | `general.startAtLogin`, `general.approveLoginItem`, `general.recordShortcut`, `general.cancelRecording`, `general.removeShortcut`, `general.usageButton`, `general.signalPresentation`, `general.resetPanelPosition`, `general.hoverUsage.<id>` | All mutate `SettingsModel`, `LoginStartModel`, `HotkeyRecorder`, or `panelController.resetPosition()`. |
| **Anbieter** | `providers.refresh`, `providers.signIn.<id>`, `providers.cancelSignIn.<id>`, `providers.authorize.<id>`, `providers.details.<id>`, `providers.removeStoredKey.<id>`, `DisclosureGroup` (non-account tools only) | Every catalog account reachable directly; missing CLIs open `ProviderDetailSheet` via `"Details"`. |
| **ProviderDetailSheet** | `detail.done`, sign-in/cancel/sign-out/copy buttons, API key save/replace/remove/authorize/hand-over, org admin key save/replace/remove/authorize, account instance add/remove | All confirmation alerts and Keychain/CLI actions wired; fits inside `640 x 460` minimum window (`ViewStateMatrixTests`). |
| **Berechtigungen** | `permissions.requestAccessibility`, `permissions.openAccessibility`, `permissions.requestScreenRecording`, `permissions.openScreenRecording`, `permissions.openAutomation`, `permissions.openLoginItems` | All trigger system TCC prompts or open the corresponding macOS System Settings pane. |
| **Datenschutz** | `privacy.revealInFinder`, `privacy.deleteSessionData`, `privacy.removeFromTools` / `privacy.reintegrate` | Reveal selects `stateURL` in Finder; delete clears state with confirmation; hook remove/reinstall updates provider configs. |
| **Über AISM** | `about.copyRevision`, `about.openOnboarding`, `about.openSupport` | Copy writes revision to pasteboard; onboarding and support open their respective surfaces. |

## Peer Reviews & Model Governance

- **Audit & implementation:** Gemini 4 Neon + read-only `Settings Auditor` subagent.
- **Cold review:** Claude Opus 5.5 (`devkit peer ask --route claude --model claude-opus-5-5`) -> **VERDICT: PASS** (non-blocking `SettingsView` `maxWidth` refinement and `UsageOverviewPresenterTests` `.checkFailed` no-quota assertion applied).
- **Codex & DeepSeek:** blocked by `devkit peer` Allowlist-Gate because `PROJECT.yaml` (`data_class: D-B`) limits `allowed_models` to Claude and Gemini 4 Neon. Policy was respected without bypass.
