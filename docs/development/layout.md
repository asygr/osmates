# Repository layout

Find the app targets, shared modules, tests and supporting files here. Use [Where code goes](conventions.md#where-code-goes) to place a change.

| Path | Contents |
|---|---|
| `README.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md` | the project's front page, how to contribute, how to report a vulnerability and the code of conduct |
| `TRANSLATION.md` | the glossary and rules for translating the app |
| `LICENSE`, `TRADEMARKS.md` | the MIT License of the code, and the trademark policy for the OSMates name and icon, which osmates.com publishes too |
| `.gitleaks.toml`, `.mailmap` | gitleaks' rules without the test fixtures and public values it would flag, and one name for the author's spellings in `git shortlog` |
| `OSMates.xcodeproj/` | Committed project, with synchronized target folders and the local packages in a Packages group; the scheme `OSMates` for the Mac `OSMatesMobile` for the iPhone and iPad app and `OSMatesWatch` for the Apple Watch app in it. |
| `UnitTests.xctestplan`, `UITests.xctestplan` | The Mac scheme's unit and UI test plans; see [Testing](testing.md). |
| `Makefile` | Task entry points; see [Building](building.md#make-targets) and [Testing](testing.md#test-targets). |
| `OSMates/` | the app: the Welcome window, the library with its machines, their snapshots and the agents' permissions, credentials, activity and recordings, the creator and its setup assistant, Settings, the menu bar extra, notifications, each machine's Settings window and the Agent windows of the person's own agent |
| `Icon/` | the app icon, an Icon Composer file the app, the worker and the iPhone, iPad and Apple Watch apps share |
| `OSMatesUITests/` | the app's UI tests |
| `OSMatesWorker/` | the worker app; one instance runs one machine |
| `OSMatesAppLauncher/` | `OSMates App.app`, the template osmatesd copies into a launcher for each app of a Windows machine |
| `OSMatesDaemon/` | `osmatesd`, the per-user LaunchAgent, built as `Contents/Helpers/osmatesd.app`, and the login job's property list |
| `OSMatesDaemonLauncher/` | `Contents/Helpers/osmatesd`, a C program that runs osmatesd's for the LaunchAgents of builds before osmatesd's bundle |
| `OSMatesCLI/` | `osmates`, the command-line tool |
| `OSMatesRemoteHelper/` | `osmates-remoted`, Remote's helper, which serves MCP over HTTP on loopback port 7330 while Local is on, and its LaunchAgent's property list |
| `OSMatesMobile/` | the iPhone and iPad app: `App/` with its composition root, `Machines/`, `Managing/`, `Screen/`, `Recordings/`, `Questions/`, `AddMac/` and `Settings/` with the views, and `Debug/` with the staged states a Debug build opens with `-scene <name>` |
| `OSMatesMobileNotifications/` | the iPhone and iPad app's notification service extension |
| `OSMatesMobileWidgets/` | the iPhone and iPad app's widgets |
| `OSMatesWatch/`, `OSMatesWatchWidgets/` | the Apple Watch app inside the iPhone app, and its complications |
| `OSMatesMobileShared/`, `OSMatesMobileGlances/` | words the mobile apps and widgets share, and the timelines and Lock Screen views of the widgets and complications; each target compiles them and has their strings in its own catalog |
| `OSMatesMobileUITests/` | the iPhone and iPad app's UI tests; `OSMatesWatchUITests/` has the Apple Watch app's |
| `OSMatesSBOMTool/` | `osmates-sbom`, the build tool that writes the SPDX document of the app and of a release |
| `Packages/OSMatesCore/` | `Sources/<Module>` of the modules a helper shares with another program, the one product `OSMatesCore`, which the app embeds as `OSMatesCore.framework` ([ADR-0220](../adr/0220-shared-framework-and-arm64e-helpers.md)); no tests of its own |
| `Packages/OSMatesEdition/` | the official app's edition: `OfficialEdition`, which only `osmatesd` links, and `Pro`, the private package only the official build's checkout has ([Editions](building.md#editions)) |
| `Packages/OSMatesKit/` | `Sources/<Module>` of every other module, and `Tests/<Module>Tests` of both packages; `Fuzz/<target>` holds seeds and fixed findings; `Frameworks/` the binary targets `make libtpms`, `make virgl` and `make dxmt` build; the fixture models the interface tests share are in `Tests/OSMatesInterfaceTests/Fixtures` |
| `Packages/OSMatesRemoteAPI/` | the contract of the remote API: `openapi.yaml`, the shared modules with their generated code in `Sources/OSMatesRemoteAPI/Generated`, the fake Mac and their tests; `Browser/`, the page at the tailnet name with its tests; `Vectors/`, the bytes every reader of them is tested against; `Tools/`, a package of its own with the generator, the document's rules and their build plugin ([ADR-0262](../adr/0262-one-remote-api-from-an-openapi-document.md)) |
| `Packages/OSMatesMobile/` | the modules below the views of the iPhone, iPad and Apple Watch apps and of their extensions, which the Mac links too as a client of another Mac, their fakes in `OSMatesMobileTesting`, and their tests ([ADR-0264](../adr/0264-iphone-and-ipad-app-in-this-repository.md)) |
| `osmates-agent/` | the guest agent, in Rust; `macos/` has its app metadata, launchd jobs and installer scripts, and `macos/capture/` the Swift package of `osmates-capture`; `src/lib.rs` exposes parsers and `src/tree/` the accessibility code; `fuzz/` is the cargo-fuzz crate |
| `plugins/osmates/` | the agent plugin: a skill for `osmates agent`, which `osmates mcp` also serves; `.claude-plugin/` is its marketplace |
| `sdk/` | the SDKs for programs that drive machines: `python/`, the `osmates` package, and `typescript/`, `@osmates/sdk`, each with its computer-use drivers, examples and tests ([ADR-0182](../adr/0182-outside-programs-drive-the-command-line.md)) |
| `integrations/` | other tools' plugins: `vagrant/`, the `vagrant-osmates` provider gem, and `hermes/`, Hermes Agent's terminal backend on the Python SDK |
| `ThirdParty/` | one folder per component from another project: its license and notices, and `component.json` with its facts |
| `Configs/` | build settings shared by every target, those of a device build of the Apple Watch app, and a release's export options |
| `scripts/` | `build/` for build inputs, `check/` for checks, `test/` for test tools, `release/` for publishing and `probes/` for platform diagnostics |
| `docs/` | architecture, the remote protocol, threat model, decisions and development docs; `reference/`, the generated CLI and MCP reference with `api.json`, `schemas/<major>/` and `requirements.json`; `releases/`, release notes; `soak/`, release soak records by chip; `legal/`, the official app's license agreement, which osmates.com publishes |
| `.github/` | `workflows/ci.yml` and `workflows/cask.yml`, the [CI checks](testing.md#ci-checks); `workflows/sdk-release.yml`, which [publishes the SDKs](releasing.md#release-the-sdks); `dependabot.yml`, which proposes new versions of the actions, the Swift packages, the guest agent's crates and the TypeScript SDK's packages; the issue forms and the pull request template |

## Target metadata

Each target folder is named after its target. Its entitlements are in `<Target>.entitlements`.
The official app's release signs the app with `OSMates/OSMatesOfficial.entitlements` instead, and every release signs
`osmatesd` with `OSMatesDaemon/OSMatesDaemonRelease.entitlements` (see
[Provisioning profiles](building.md#provisioning-profiles)).
Most Info.plist values come from `INFOPLIST_KEY_*` build settings. These entries use explicit plist files:

- `OSMates/Info.plist` holds the URL scheme and document types for ISO images and IPSW files
  ([ADR-0122](../adr/0122-file-opening-selects-machine-creator.md)).
  It also holds Sparkle's feed, key and checks. The feed is the same public appcast in every build
  ([ADR-0216](../adr/0216-one-public-appcast-for-both-channels.md)). Only the release sets the key through
  `SPARKLE_PUBLIC_ED_KEY`, so no other build checks for updates
  ([ADR-0083](../adr/0083-notarized-releases-and-sparkle-updates.md)).
- The app and worker plists both hold `OSMatesReleaseChannel`, from `OSMATES_RELEASE_CHANNEL`, which the release sets
  to `beta` for a beta tag ([ADR-0092](../adr/0092-publishing-docs-with-each-release.md)).

- `OSMatesMobile/Info.plist` lets the iPhone and iPad app connect to a Mac by IP address, whose certificate no authority
  signs and whose key the app pins itself, and open several windows. `OSMatesWatch/Info.plist` does the first for the
  Apple Watch app. The words for the camera, Face ID, the local network and saving to the photo library, which the
  system's share sheet offers for a picture or a video, are build settings, with their Vietnamese in
  `OSMatesMobile/InfoPlist.xcstrings`. The app browses for no Bonjour service, so it names none.
- The five programs of that app hold `OSMatesAppGroup`, and the app and the notification extension
  `OSMatesCloudContainer`. Both are empty unless `OSMATES_MOBILE_ICLOUD` is `YES`, which only
  `scripts/release/mobile.sh` sets ([Release the iPhone and iPad app](releasing.md#release-the-iphone-and-ipad-app)).
  That also signs them with their entitlements files, which need the OSMates team's profiles
  ([ADR-0274](../adr/0274-questions-and-notifications-on-the-phone.md)).
- Each program of that app has a `PrivacyInfo.xcprivacy`. Its `NSPrivacyAccessedAPITypes` names the APIs of
  [Apple's list](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)
  that the target's own code or the package code linked into it calls, so change it with the code that calls one. App
  Store Connect refuses a build that leaves one out.
- `Configs/OSMates.ckdb` is the schema of the iCloud container
  ([ADR-0281](../adr/0281-app-store-release-of-the-mobile-app.md)).

See [Releasing](releasing.md#version-and-notes) for version settings.
Executables have lowercase Unix names (`osmates`, `osmatesd`). Targets and modules use the `OSMates` prefix
so a module never shadows an Apple framework's name.

See also: [Development docs](index.md), [Architecture](../architecture.md), [Building](building.md).
