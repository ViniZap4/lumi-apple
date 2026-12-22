# lumi-apple

SwiftUI multi-platform client for [Lumi](https://github.com/ViniZap4/lumi) — runs on iOS, iPadOS, macOS, and visionOS.

Like the Go TUI, this client can either open a local folder/iCloud Drive vault or bind to a self-hosted lumi-server v2 instance. Native vim motions, live markdown rendering, 12 shared themes.

## Status

**Phase A — skeleton.** Boots to an empty state with a working theme picker. Domain types and the 12-theme catalog land first; vault picker, markdown rendering, vim engine, and server sync follow in subsequent phases.

## Requirements

- macOS 26+ (the Mac target since Phase 3; iOS 18 / visionOS 2 still compile but do not ship)
- Xcode 26+ with Swift 6.2 (`swift-tools-version: 6.2`)
- `xcodegen` to materialize the Xcode project (installed by `make bootstrap`)

## Signing (Developer Program pending)

Releases are **ad-hoc signed and not notarized** (Phase 3 owner decision Q4 (b)):
`DEVELOPMENT_TEAM` stays empty, the release build uses `CODE_SIGN_IDENTITY=-`,
and the first launch needs right-click → Abrir. No build step notarizes,
staples or requires a Team ID, so nothing fails without the program.

What works on an ad-hoc build: App Intents / App Shortcuts / Siri,
CoreSpotlight, Foundation Models, Writing Tools, MenuBarExtra, Services,
Liquid Glass. Each of those work packages must still be checked on an
ad-hoc-signed build; an OS feature that refuses one is reported, not worked
around.

When the Apple Developer Program (US$ 99/yr) is joined, these steps are added:

1. Set `DEVELOPMENT_TEAM` in `project.yml` and sign with the *Developer ID
   Application* certificate (keep `ENABLE_HARDENED_RUNTIME: YES`; the main
   app stays unsandboxed, outside the Mac App Store).
2. Notarize the DMG: `xcrun notarytool submit Lumi.dmg --keychain-profile <profile> --wait`,
   then `xcrun stapler staple Lumi.dmg`; the release job then signs instead
   of ad-hoc signing.
3. Only then: App Groups (`group.<TEAM>.lumi`), widget / Control Center
   extensions and keychain sharing, which need a provisioned entitlement and
   are out of Phase 3.

## Layout

```
apple-client/
├── Package.swift            # SPM workspace: LumiKit + LumiUI
├── Sources/
│   ├── LumiKit/             # platform-agnostic core (no SwiftUI)
│   │   ├── Domain/          # Vault, Note, Folder, errors
│   │   ├── Filesystem/      # security-scoped bookmarks, atomic writes (Phase B+)
│   │   └── Network/         # REST + WS client (Phase E+)
│   └── LumiUI/              # shared SwiftUI surface
│       ├── Theme/           # Themes (catalogue in LumiKit/Themes), environment injection
│       └── Components/      # editor, markdown render (Phase B–D)
├── Tests/
│   ├── LumiKitTests/
│   └── LumiUITests/
├── App/
│   ├── Sources/             # @main app target
│   └── Resources/           # entitlements, assets
├── project.yml              # xcodegen — generates Lumi.xcodeproj
├── Makefile                 # bootstrap / build / test / open
└── .github/workflows/ci.yml # build matrix on iOS / macOS / visionOS
```

`LumiKit` MUST NOT import SwiftUI — this is an architectural invariant so the core stays portable and headless-testable.

## Quickstart

```bash
make bootstrap   # installs xcodegen, swiftlint, swiftformat (Homebrew) and generates Lumi.xcodeproj
make open        # opens the project in Xcode
make build       # swift build (LumiKit + LumiUI only)
make test        # swift test
```

## Phasing

| Phase | Scope |
|-------|-------|
| A | Skeleton, theme system, app shell, CI |
| B | Markdown render + media |
| C | Plain editor + atomic write |
| D | Vim engine (TextKit 2 + state machine) |
| E | Server client + snapshot+diff sync |
| F | WebSocket live notifications |
| G | visionOS polish, iCloud, App Store metadata |
| H | Yjs CRDT (yswift), live presence/cursors |

## License

Same as the parent monorepo.
