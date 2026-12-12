# CLAUDE.md

Oko is an iOS voice assistant (Polish first, English too). The app transcribes speech on device and sends it to the Oko proxy, a self-hosted server that forwards it to Claude. Claude's tool calls run on the phone. Replies are spoken through ElevenLabs via the proxy, with `AVSpeechSynthesizer` as the fallback. **The proxy lives in a separate repository**, and the code calls it "the relay" (`RelayClient`). The proxy owns the system prompt; the app owns the tools.

## Commands

- Build: Xcode `BuildProject`, or `xcodebuild -project Oko.xcodeproj -scheme Oko -destination 'generic/platform=iOS Simulator' build`
- App tests (Swift Testing, hosted in the app): `xcodebuild -project Oko.xcodeproj -scheme Oko -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:OkoTests test`
- Package tests (run on the Mac, fast): `cd OkoKit && swift test` (add `-c release` for the name-matching performance test)
- Demo without a backend: launch with `-OkoUITestMode` (Debug only; fake chat, speech and alarms). Add `-OkoUITestTranscript "<text>"` to change what the fake user says, and `-OkoUITestInstalledApps spotify` to treat Spotify as installed (the fake chat calls the Spotify tools when the transcript mentions Spotify and the app sends them). Add `-OkoUITestAlarms` to start with two alarms and a timer, for the alarm list.
- What's New panel: launch with `-OkoShowWhatsNew` (Debug only) to show the latest release notes right away, over onboarding too, without reading or recording the launched version. Add `-AppleLanguages "(pl)"` for Polish.

Always run `xcodebuild` with a tool timeout. Never use a long `sleep` to wait for a run.

## Configuration

Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig`, which is git-ignored. Then set:
- `OKO_SERVER_URL` — the proxy's base URL without `/v1`. Write it as `https:/$()/<host>`, because `//` starts a comment in xcconfig files.
- Optional, Debug only: `OKO_SERVER_URL_OVERRIDE` for a proxy on your Mac (`http:/$()/127.0.0.1:8000`) and `OKO_DEV_ATTEST_BYPASS_TOKEN`. The token is sent as `X-Oko-Dev-Bypass` only when App Attest is unsupported, i.e. in the simulator. The proxy must run with `OKO_ENV=local`.

While the URL is missing, `AppConfig.isConfigured` is false and sign-in reports that no server is configured.

`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` live in `Config/Base.xcconfig` and are shared by the app and the widget extension, which App Store Connect requires to match. Bump them there, not in a target's General tab, which writes a per-target override into `project.pbxproj`.

Bundle IDs are `pl.bartekk.Oko` and `pl.bartekk.Oko.OkoWidgets`, the team is `NZ625X79RT`, and the App Group is `group.pl.bartekk.Oko`. If the bundle ID changes, also update `OKO_APP_GROUP` and the Control kind in `OkoWidgets/StartListeningControl.swift`.

Debug builds are a separate app, "Oko Dev", so they can sit next to an installed release build. They use `pl.bartekk.Oko.dev` and `pl.bartekk.Oko.dev.OkoWidgets`, the App Group `group.pl.bartekk.Oko.dev` and the URL scheme `oko-dev`; the last two are set in `Config/Debug.xcconfig`. The two apps share no data, sign-in or settings.

## Layout

- `Oko/` — app target. Uses a file-system-synchronized group, so new files are picked up automatically. Do not hand-edit `project.pbxproj` for source files.
  - `Session/` — `SessionController` (the `@Observable` state machine) and `SessionController+Turn.swift` (the model-call loop, routing, pending results, chips, failures).
  - `Tools/` — `ToolRouter` (decode → lock → foreground → executor), `ToolTypes`, `HandleTable`, and one file per executor group in `Executors/`.
  - `Network/` — `RelayClient`, `ChatClient` (SSE, timeouts, 401 retries), `TTSClient` (WebSocket).
  - `Identity/` — Sign in with Apple and the proxy's token endpoints (`ServerAuthClient`), plus the `AttestService` actor.
  - `Integrations/` — `Integration` (the bundled catalog: requirements and the user-facing tool text), `MusicProvider`, and `IntegrationSnapshot` (what one session uses).
  - `Audio/`, `Speech/`, `Shortcuts/`, `LiveActivity/`, `Settings/`, `UI/`.
  - `App/AppDependencies.swift` — the service container (`AppModel.shared`), and the place where the UI-test fakes are swapped in.
- `OkoWidgets/` — Control, session Live Activity, AlarmKit Live Activity. Depends on `OkoKit` only.
- `OkoKit/` — local package, products `OkoKit` and `OkoNameMatch`. Code that only works on iOS is wrapped in `#if os(iOS)` so `swift test` runs on macOS.
- `OkoKit/Sources/OkoKit/Resources/tools.json` — each tool's routing metadata, description and JSON Schema. An `integration` key marks a tool that belongs to an integration. `ChatPrompt.swift` builds the `/chat` body from it, plus the per-call `context` (language, local time, voice preset, shortcuts, `music_provider` when it isn't Apple Music, and `writing_samples` when the user set some). Shortcuts carry `use_writing_style: true` only when their input should be written in the user's style and there are samples; both are fixed for the session in `SessionRuntime`. The proxy turns that context into the system prompt; the prompt text is not in this repo.
- `OkoKit/Tests/OkoKitTests/Fixtures/chat_tools.json` — every tool definition this app version can send. The proxy forwards only definitions whose hashes it knows, and builds that list from this file.
- `Config/*.xcconfig` — `OKO_*` keys reach the app as `Oko*` Info.plist keys, read by `AppConfig`. Secrets go in the git-ignored `Config/Local.xcconfig`.

## Conventions and gotchas

- **Swift 6 language mode, with `MainActor` as the default isolation in the app and widget targets.**
  - Mark types used off the main thread `nonisolated`, e.g. Codable models and `Sendable` clients.
  - Closures that run on audio threads, such as tap blocks and buffer completions, must be built in a `nonisolated` context. Otherwise they trap at runtime.
- **Non-Sendable frameworks:** use `@preconcurrency import` for AlarmKit, ActivityKit and MusicKit. Call `AlarmManager` async APIs through `@concurrent nonisolated static` helpers.
- **`MemberImportVisibility` is on.** Any file that uses `Log` needs `import os`. Files using `@Observable` need `import Observation`, and `IndexSet` move/remove helpers need SwiftUI.
- **`@State` is a macro in SDK 27.** Never assign in `init` to an `@State` that has an initial value. Use `_x = State(initialValue:)` with no default.
- **`private(set)` blocks extension files.** It isn't visible from `SessionController+Turn.swift`; that's why `transcript` and `statusLine` are plain `var`.
- **Privacy rules:**
  - Never log transcripts, replies, tool data or names. Log only state, error codes and timings with `privacy: .public`.
  - Persist nothing beyond the settings keys, `shortcut-mappings.json` and Keychain items.
- **Thinking blocks are bound to everything before them.** The API rejects a block once `system`, `tools` or an earlier message has changed, and the proxy's `system` includes the local time. So `runTurn` keeps one `now` for a whole turn, and `Conversation.appendUserUtterance` removes all earlier thinking blocks and is the only place that trims. Don't edit history during a turn. Only `text` blocks are spoken.
- **Numbers in replies are `{{shown|spoken}}` markers.** The proxy's prompt asks for digits on screen and words for speech (ElevenLabs misreads digits, especially in Polish). `SpeechMarkupSplitter` (OkoKit) splits each text block while it streams: the shown part goes to the transcript, the spoken part to `ReplySpeechSegment`. `Conversation` keeps the raw marked-up text, so the model keeps seeing the pattern. Anything else that displays reply text must go through `SpeechMarkup.displayText`.
- **Native IDs never reach the model.** Use `HandleTable` handles: `a#` alarms, `e#` events, `r#` reminders, `c#` contacts, `s#` shortcuts.
- **Strings:**
  - UI text lives in `Oko/Resources/Localizable.xcstrings`.
  - Anything shown in the *assistant* language (confirmations, progress labels, transcript errors) goes in `Assistant.xcstrings` and is read through `AssistantStrings`.
  - Every key needs a `translated` Polish value; the completeness test enforces this.
  - Xcode sometimes re-adds keys with English only, e.g. `CFBundleName` in `InfoPlist.xcstrings`. Fix them when the test flags them.
- **Polish text written by the app must avoid gendered first-person verbs.** Write "Nic nie usłyszano", not "Nie usłyszałem", because the voice's gender varies.
- **Adding or changing a tool takes five steps:**
  1. Add the tool to `tools.json`: metadata, description and `input_schema`. A `local_confirm` tool's description must start with `[device confirms]`; a test checks this.
  2. Add a case to `ToolName`. Integration tools go after the core tools, in both the enum and the file.
  3. Write an executor and register it in `ToolRouter.standard`. Its `Input` must decode exactly the schema's argument names.
  4. Add Assistant strings for its confirmation and progress label (`tool.<name>.progress`).
  5. Regenerate the tool fixture (`cd OkoKit && OKO_UPDATE_FIXTURES=1 swift test --filter toolFixtureIsCurrent`), then in the proxy run `python -m oko_proxy known_tools add <this repo>/OkoKit/Tests/OkoKitTests/Fixtures/chat_tools.json --app-version <MARKETING_VERSION>`. Deploy the proxy before the app ships: until then it drops the new or changed definitions. Any change to a name, description or schema counts, including wording.
  Update the proxy's prompt only if the tool adds behaviour the system prompt must explain, such as a new error code.
- **What's New** (`UI/WhatsNew/`): after an update, someone who finished onboarding before that launch sees the newest `ReleaseNotes` between their last launched version (`settings.lastLaunchedVersion`, `nil` before 1.1) and the current one, once, on the session screen. First installs and versions without notes show nothing. To announce a release, add a `ReleaseNotes` entry with Polish strings; the rule itself is `WhatsNewPolicy` in OkoKit.
- **Integrations** are optional, bundled sets of tools for another app, off by default (`settings.enabledIntegrations`).
  - Each one can list requirements, such as an app being installed (checked with `canOpenURL`, so its scheme must be in `LSApplicationQueriesSchemes`).
  - Its tools are sent only while it is on and every requirement is met. That is decided once at session start (`IntegrationSnapshot`), like the shortcut handles, and `ToolRouter` refuses tools of inactive integrations.
  - The integration page shows the user-facing title and summary from `Integration.swift`, which are never sent. The model gets only the `tools.json` description.
  - Adding one: an `IntegrationID` case, an `Integration` entry whose `tools` list exactly the `tools.json` tools with that `integration` (a test checks this), and the five tool steps above.
  - The default music app (`settings.defaultMusicProvider`) falls back to Apple Music while its integration isn't active.

## Simulator

- **A stuck simulator can hang test runs.** If a run finishes its tests but `xcodebuild` never exits, the simulator's audio system is stuck (this happened after interactive runs). Fix it with `xcrun simctl shutdown <id>`, then boot it again.
- **App Attest is unavailable in the simulator.** Without `OKO_DEV_ATTEST_BYPASS_TOKEN`, the app shows "Device not supported". Use demo mode, or the bypass against a local stack.
- **The active Xcode scheme can drift to `OkoWidgetsExtension`.** Switch back to `Oko` before running.
