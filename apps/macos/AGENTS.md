# Ziran for macOS — Agent Guide

Native macOS 14+ companion client (`Ziran.app`) for `jcode` and `pu`, speaking Wire Protocol v5 (`ziran-v5` over QUIC/UDP `:7645` with WebSocket fallback on TCP `:7644`) to `adapter-v5/`.

> **Wu wei:** fewest files, fewest lines, zero third-party dependencies (Apple system frameworks and system `zlib` only), low idle CPU/RAM, nothing forced.

---

## Repo Map

```
apps/macos/
  AGENTS.md                 # This guide: rules, Ponytail ladder, SKIP markers
  Package.swift             # Swift 6 / macOS 14+ SwiftPM manifest (zero external deps)
  Makefile                  # make, make test, make app, make run
  Resources/
    Info.plist              # Bundle metadata, ATSApplicationFontsPath=Fonts, local network note
    Fonts/                  # EB Garamond (Regular, Medium, Italic) + JetBrains Mono (Regular, Medium)
    Scenes/                 # Public-domain paintings, pre-blurred washes, day/night paper grain
  Sources/Ziran/
    App/                    # Entry point, WindowGroup, MenuBarExtra, Commands, UNUserNotification
    Wire/                   # Framing (+gzip), QUIC (0x01..0x04), WebSocket fallback, Envelope, Pairing, LocalAdapterLauncher
    State/                  # Single source of truth: sessions, threads, send queue, plan, swarm, settings
    Views/                  # One file per screen/surface (Main, Sidebar, Thread, Markdown, Plan, Swarm, Start, Settings, MenuBar, Palette, Brush, Unavailable)
    Look/                   # Colour tokens, typography, motion curves, trigram seals, paper grain
  Tests/ZiranTests/         # Unit tests + live adapter-v5 integration tests
```

---

## Build & Test

```sh
cd apps/macos
make          # swift build (debug)
make test     # swift test (unit + live local adapter-v5 integration if go is available)
make app      # builds release binary + bundled Contents/Helpers/ziran-adapter-v5, assembles build/Ziran.app with fonts/scenes, ad-hoc signs
make run      # builds Ziran.app and launches it
```

---

## Non-Negotiable Rules

1. **Disconnect never cancels.** Navigating away, closing a window, backgrounding, or losing the socket never sends `operations.cancel`. Only the user clicking **Stop** (or pressing `⌘.`) sends `operations.cancel` for that session only.
2. **Honest send states.** Every outgoing prompt tracks distinct states: `draftSaved` -> `sending` -> `sentToServer` (adapter accepted response) -> `accepted` (turn started/streaming) or `deliveryUnconfirmed` (socket lost after write; **never** auto-resend).
3. **Capability gating.** Read backend capabilities from `hello` / `backends.list`. Hide `Plan`, `Swarm`, `Steering`, `Permissions`, `ReasoningEffort`, and `Checkpoints` wherever the backend sets them `false` (`pu` has `checkpoints` and no `plan`/`swarm`/`steering`/`permissions`/`effort`; `jcode` has no `checkpoints`).
4. **Honest unavailable views.** Views not supported by `adapter-v5` yet (`Background`, `Memory, tools, accounts`) show `"not available on this server yet"` with zero sample data or fake numbers.
5. **No red or orange.** Errors and warnings use ink and the indigo seal accent (`#2E4374` day, `#93A6D9` night). Only macOS traffic lights draw red/amber/green.
6. **No Chinese characters.** Agents use trigram seals (three strokes, solid=1, broken=0, top-to-bottom).
7. **Low energy & no polling when streaming.** Use event streams (`0x02` live, `0x04` metadata). Pause breathing animations when the window is inactive or Reduce Motion is enabled.
8. **File & function comments.** Every `.swift` file opens with a header explaining **WHY**, **WHAT**, **WHERE**, and **INVARIANTS**. Every function has a short comment explaining what it does and why.

---

## The Ponytail Ladder

Climb only when the simpler rung demonstrably fails:

1. **Rung 1 — Pure SwiftUI + `Foundation` / `Network.framework`:** `NavigationSplitView`, `.inspector`, `WindowGroup`, `Settings`, `MenuBarExtra`, `URLSessionWebSocketTask`, `NWConnection` + `NWProtocolQUIC`.
2. **Rung 2 — Minimal AppKit bridge (`NSViewRepresentable` / `NSImage`):** Used *only* where macOS 14 SwiftUI stops:
   - `WindowObserverNSView` for `isMovableByWindowBackground`, paper window backing color (no bright flash in Night mode), and `NSWindow.didChangeOcclusionStateNotification` / `NSApplication.didHideNotification` visibility tracking.
   - `DriftingPaintingNSView` (`CALayer` + `CABasicAnimation`) for the 34-second sidebar painting drift on WindowServer GPU (~0.0–0.1% idle CPU vs ~20% under SwiftUI `.repeatForever` / `TimelineView`).
   - `NSEvent.trackSwipeEvent` for two-finger horizontal swipe between threads.
   - `NSHapticFeedbackManager` on send stamp and `MenuBarTrigramIcon` template `NSImage` for `MenuBarExtra`.
   - `CTFontManagerRegisterFontsForURL` fallback when running unbundled (`swift run` / `swift test`).
3. **Rung 3 — System C `zlib` (`import zlib`):** Used only for RFC 1952 gzip decompression/compression (`FlagGzip = 0x02`) in `Wire/Framing.swift` so we stay 100% compatible with Go `compress/gzip` without third-party packages.

---

## Intentional Omissions (`SKIP:`)

- `SKIP: Background tasks, overnight/delayed/batch jobs, Ambient mode` — `adapter-v5` has no `background.*` or `ambient.*` RPCs yet. View renders `"not available on this server yet"`.
- `SKIP: Memory (list/search/forget), MCP tools, Accounts & usage windows, Hooks` — `adapter-v5` has no `memory.*`, `mcp.*`, `accounts.*`, or `hooks.*` RPCs yet. View renders `"not available on this server yet"`.
- `SKIP: Per-agent swarm direct messaging & stopping individual swarm workers` — `adapter-v5` `operations.dispatch` and `operations.cancel` target `session_id`, not individual swarm subagent sessions directly unless exposed as sessions. Swarm view parses tool/agent events leniently from existing session events and marks per-agent direct controls unavailable until `adapter-v5` adds them.
- `SKIP: Panels as external editable files & voice dictation` — `adapter-v5` has no panel-file sync or audio upload RPCs yet; panel tool outputs render inline when present in tool events.
- `SKIP: macOS 15-only TextRenderer per-word fade & .windowBackgroundDragBehavior` — Target is macOS 14.0+; AppKit `WindowObserverNSView` covers macOS 14 and 15 identically without duplicate code paths.
- `SKIP: Bonjour/mDNS remote adapter auto-discovery` — Local adapter discovery probes `localhost:7644/health`; remote servers connect via host/code or `ziran://pair` link until `adapter-v5` advertises a Bonjour service.
- `SKIP: Apple Developer ID notarization & Sparkle` — Build produces an ad-hoc signed `build/Ziran.app`; no release/distribution tooling.
