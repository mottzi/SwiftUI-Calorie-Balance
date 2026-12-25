## Downloads folder

The downloads folder is `/Users/berken/Library/Mobile Documents/com~apple~CloudDocs/Downloads`.

## Marketing assets and website

The [Count.kcal website](https://count.mottzi.codes) lives in a separate Codex project at `../Count.kcal-Marketing/` relative to this repository’s root. Read the [marketing repository’s AGENTS.md](../Count.kcal-Marketing/AGENTS.md) before making changes there.

- Keep marketing assets out of the app repository, including temporary exports. Save design masters, App Store screenshots and preview videos, social graphics, and promotional copies of app assets in `../Count.kcal-Marketing/Marketing/`. Put files served by the website in `../Count.kcal-Marketing/assets/`.
- Keep original icons, asset catalogs, and other resources used by the app, watch app, widgets, builds, previews, or tests here, even when marketing also uses them. Screenshots and recordings used for development or QA can stay here.
- Before finishing a task that creates or changes assets, check the files you worked on, including untracked and ignored outputs. Move any marketing-only files you created into the marketing repository and verify the copies before removing the originals. Avoid overwriting existing files. If you find unrelated or ambiguous files, leave them in place and flag them for review.

## App verification handoff

Use the verification workflow appropriate to the task. Run both workflows only when the user explicitly requests both.

- **Simulator testing** always uses Sharing Cloud B. For interactive verification, follow the simulator streaming instructions below.
- **Manual verification on physical iPhones** uses the `manual-iphone-testing` skill with Device Hub and a GPT-6.1 Terra operator. Leave simulators and their streams untouched during physical-only testing.

After iOS app changes, install the latest build only on the selected devices. On physical iPhones, complete installation before attempting an optional launch as a separate step. For simulator testing, install and launch as usual. After interactive verification, leave the app open on the affected screen. Preserve device data, Apple Account sign-ins, and existing sharing connections. Close debugger and log-capture sessions you started.

If the user shuts down a simulator or stops its stream, stop any agent trying to restore it. Do not restart it until the user requests it.

## Builds

For local physical iPhone builds, use `-destination generic/platform=iOS COUNT_SHARING_ENVIRONMENT=Production`. Always use `Scripts/install-iphone-production.py <path-to-Count.kcal.app> <selected-device-UDID> [...]` for the following steps.

1. Run `--check-only` for preflight, then `--install-only` for all selected iPhones. Stop on any build, preflight or installation failure. Never install an unchecked product or re-sign it by hand.
2. After successful installation, try `--launch-only` separately unless the user requested installation only. A locked iPhone can prevent launch. Report installation and launch outcomes separately. Do not reinstall just to retry a launch.

Simulator builds use Development.

Avoid cold builds when possible. Reuse compatible build and dependency caches, including those created by other chats, when appropriate for the project, configuration, and toolchain. Use a clean build when needed for correctness or diagnosis, and do not disrupt another active build.

For authorized internal TestFlight releases on the Mac mini, use `~/.local/bin/count-kcal-testflight check`, then `export <build-directory>` and `upload <build-directory>` with that helper. It uses the local Apple Distribution certificate and App Store Connect API key. See `~/.local/share/count-kcal-testflight/README.md` for verification steps. Check the build number, internal audience and existing uploads before delivery. During a locked-screen export on Xcode 27.2, Keychain access failed and the Apple Accounts list was empty after unlock. The helper passed an unattended export with the screen unlocked. If Keychain access fails, defer signing until unlock and avoid repeated Xcode account retries.

## Simulator streaming

The ommtzi-associated simulator is **Sharing Cloud B**. Its UDID is `ADCA6587-620E-4CB7-AB4B-3AD948C8505D` on the MacBook Pro and `EC73E892-6D86-4394-A6B2-31BF8AA09F0F` on the Mac mini. Select the UDID for the current Mac and verify its identity with `xcrun simctl list devices` before use. When serving it with serve-sim, proactively run `npx --yes serve-sim@latest repair-input -d <current-Mac-UDID>` before starting the stream. This restarts SpringBoard and closes running apps, so reopen the app afterward. Reload the browser page after restarting serve-sim. Do not require a separate interaction test every time.

Sharing Cloud B uses a dummy Apple Account, and the MacBook Pro simulator has an existing sharing connection with the user's physical iPhone, which uses the user's own Apple Account. The Mac mini simulator has a separate identity and its account and sharing connection must be verified independently. Preserve the existing connection, accounts, and device data when testing the app's sharing feature.

For interactive simulator verification, use Sharing Cloud B through serve-sim, orchestrated by a GPT-6.1 Terra subagent with high reasoning effort. Open the stream in the user's visible in-app browser before testing so the user can watch the interaction. Reuse an existing Sharing Cloud B stream and browser tab across turns when available. Open a new one only when needed. Leave the app on the affected screen with the stream and browser tab open afterward unless the user requests otherwise.

## Agent skills

### Issue tracker

Issues live as local Markdown files under `.scratch/calorie-card-sharing/issues/`. See `Docs/agents/issue-tracker.md`.

### Triage labels

Use the default five triage labels. See `Docs/agents/triage-labels.md`.

### Domain docs

Use one root `CONTEXT.md` and `Docs/adr/` for this single-context repository. See `Docs/agents/domain.md`.
