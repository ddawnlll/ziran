# Ziran macOS typography verification

## Engineering and code impact

Baseline: `d253517`. Scope: native macOS app only.

| Finding in baseline | Correction |
| --- | --- |
| `Look/Typography.swift` and `App/ZiranApp.swift` registered five bundled EB Garamond and JetBrains Mono faces. UI call sites picked serif/mono for titles, controls and metadata. Some weights were collapsed to the bundled medium face; other SwiftUI styling requested additional traits. Source alone does not establish that the OS synthesized any specific glyph. | [`ZiranFont`](../../../apps/macos/Sources/Ziran/Look/Typography.swift) is the single role map for SwiftUI and AppKit. It uses native system faces and reserves the system mono face for code and technical output. Removed registration, plist font path, packaging step and five TTFs (1.65 MiB). |
| `Views/MarkdownView.swift` already rendered attributed prose with `NSTextView`, while most other text was native SwiftUI. This was not a web font or custom glyph-rasterizer problem. Prose used different font metrics, fixed leading, and decorative italic quotes. | Explicit TextKit 2 initialization, native font metrics with proportional extra leading, paragraph breaks and plain quote typography. Selection, indentation, native shaping and kerning, Unicode fallback, and code block scrolling are retained. The bridge skips redundant text container updates. |
| `Look/Tokens.swift`, `Views/MainWindowView.swift` and `Views/ThreadView.swift` applied scale transitions to some content-bearing controls. These could soften text during motion, but are not evidence of steady-state blur. No app-owned glyph textures, text shaders, explicit fixed backing scale, or manual glyph-position rounding were found. | Removed scale transitions from text-bearing surfaces, kept fades and decorative motion, and left rasterization/backing scale to macOS. Only whole-view height is rounded for layout, not glyph positions. |
| Paper grain was behind the text, not a glyph mask, but competed with the UI across large surfaces. | Flat reading surface, grain restricted to a low-opacity decorative wash behind content, and landscape art retained in the sidebar. |
| `Views/MainWindowView.swift`, `Views/SidebarView.swift` and `Views/ThreadView.swift` used custom navigation chrome, decorative labels and mixed font hierarchies. | Native segmented picker where capabilities expose multiple destinations, standard sidebar truncation, simpler secondary labels, and a 14-point native multiline composer. Existing input and reading-size bindings remain in place. |

### Matched image pairs

Actual SwiftUI/AppKit views rendered by the same snapshot harness with identical fixture content, dimensions and 2× backing scale. These are hosted-view captures, not screenshots of the live window chrome.

| Surface | Point size / pixel size | Before | After |
| --- | --- | --- | --- |
| Rich Markdown and composer | 820×820 / 1640×1640 | [PNG](before/rich-markdown-day.png) | [PNG](after/rich-markdown-day.png) |
| Sidebar | 260×740 / 520×1480 | [PNG](before/sidebar-day.png) | [PNG](after/sidebar-day.png) |

The Markdown pair shows the new title/body hierarchy, quote without forced italics, aligned nested list markers, and technical text distinguished from its controls. The same-size AppKit reference is an automated comparison against `NSFont.systemFont` and `NSFont.monospacedSystemFont`, not a side-by-side Finder, Notes, Messages or Xcode capture. A separate Core Text test found no missing glyphs for Turkish, German, Japanese, Chinese and emoji. A hosted-view test confirms text reflows on resize.

### Benchmarks and checks

Apple Silicon Mac, built-in Retina display. Three alternating baseline/candidate runs of the [same benchmark](../../../apps/macos/Tests/ZiranTests/TypographyBenchmarkTests.swift). The measured fixture contains 24 mixed-script Markdown sections. Each run discards its first six samples and measures 30 native-host resizes and CPU viewport bitmap draws. Values below are medians of the per-run percentiles, not pooled samples and not on-screen frame times.

| Measurement | Before | After |
| --- | ---: | ---: |
| Native hosted layout p50 / p90 | 0.599 / 0.783 ms | 1.134 / 4.295 ms |
| CPU viewport bitmap draw p50 / p90 | 1.190 / 1.546 ms | 1.886 / 2.627 ms |
| Disconnected release launch RSS at 3 seconds, median of three | 105.67 MiB | 111.89 MiB |

Baseline run-to-run ranges were 0.554–1.318 ms for layout p50 and 1.443–3.134 ms for draw p90. Candidate ranges were 1.034–1.264 ms and 2.345–2.650 ms respectively. Candidate layout p90 was 2.924–4.900 ms compared with 0.674–3.799 ms. These are small, variable samples, but they do not establish performance parity. RSS rose by 6.22 MiB in the launch sample; steady-state attribution was not measured.

- Built and verified the signed release bundle and helper, then launched the real app with a disconnected test selection. Production daemon untouched.
- Native visual suite: 26 passed, one opt-in live test skipped. All six focused benchmark runs passed. JS typecheck passed and 139 JS tests passed.
- Root JS lint is blocked by generated SwiftPM checkout files and missing imports in the unrelated Stillness app. Excluding `.build` (and its generated files) still leaves the missing imports. Browser E2E and mobile app builds were not run; those surfaces were unchanged.

## Release decision

Implementation and 2× hosted visual verification are complete. Performance-neutral sign-off is not: the benchmark shows a slower layout tail and the launch RSS sample is higher. Physical non-Retina and display switching, a live native-app visual comparison, a long-transcript scrolling/frame trace, and an interactive keyboard walkthrough remain unverified. The Swift model stress test is not a substitute for a rendered scrolling test.
