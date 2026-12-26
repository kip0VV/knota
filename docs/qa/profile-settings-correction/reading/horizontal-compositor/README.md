# Reading: horizontal compositing regression (27 December 2026)

This is a distinct defect from the previous vertical scroll-anchor race.

## Actual feedback recording

The owner supplied a 14.001667-second, 2344×1648 native recording, nominally
60 fps. Only the resulting coordinates/timestamps are retained here, **not the
recording, screenshot, or any of its visible note content**. A fixed heading
pixel template was matched in consecutive decoded frames (>0.994 template
match). Coordinates are in the original frame, at the same template origin.

| Command | First changed native frame (s) | First heading X (px) | Settled frame (s) | Settled X (px) |
| --- | ---: | ---: | ---: | ---: |
| Hide | 6.3333 | 226 | 6.3500 | 406 |
| Show | 6.5333 | 958 | 6.5500 | 778 |
| Hide | 6.7333 | 226 | 6.7500 | 406 |
| Show | 6.9333 | 958 | 6.9500 | 778 |
| Hide | 7.1167 | 226 | 7.1333 | 406 |
| Show | 7.4667 | 958 | 7.5000 | 778 |
| Hide | 8.0167 | 226 | 8.0333 | 406 |
| Show | 8.5500 | 958 | 8.5667 | 778 |
| Hide | 9.2000 | 226 | 9.2333 | 406 |
| Show | 9.6500 | 958 | 9.6667 | 778 |

The short reader is at the top. Stable shown X=778, hidden X=406. The first
native frame overshoots by **180 physical pixels** in either direction and
then corrects 1–2 frames later (~17–33 ms). The previous vertical DOM Y
tests and viewport-relative WK snapshots cannot detect this. The same
recording also briefly shows an old library outline over the expanded
document; that is separate from the text translation.

## Root cause and targeted fix

Before: the native web view filled the entire right pane. Its horizontal
origin moved immediately when the library toggled. The body then centered
a second time in its newly rendered CSS viewport (`max-width:760px;
margin-left:auto;margin-right:auto;width:calc(100% - 48px)`). The old WebKit
backing pixels are shifted to the new native origin before CSS recentering
commits. This explains the opposite-signed overshoot in both directions.

After: `MarkdownPreviewContainer` calculates the native web view's leading
edge synchronously from its pane: `max(0,(paneWidth-808*zoom)/2)` for the
comfortable-width mode, zero for full width. Its trailing edge stays at the
pane edge. The body keeps the constant 24 CSS-pixel left margin and 760px
maximum width, so previously rendered pixels and the new layout share the
same left coordinate. This is native column geometry, not an animation,
blank cover, delayed movement, new render, or scroll offset reset.
Existing CSS scroll thumb stays at the **pane's right edge**. The native
leading blank area forwards genuine wheel input and signals the existing
DOM scroll ownership; it uses the editor's actual background color. PDF
has its own exporter/WebKit instance and is not changed.

## Before/after native probe

[Source](probe-main.swift), [actual output](probe-result.txt). Run on macOS
from the repository root; the test extracts the production container to
avoid maintaining a separate implementation. It uses a synthetic,
non-foreground AppKit window and real WKWebView CSS layout.

```bash
scratch=$(mktemp -d)
python3 - "$scratch" <<'PY'
from pathlib import Path
import sys
source = Path("Sources/SimpleNotes/MarkdownPreview.swift").read_text()
container = source[source.index("final class MarkdownPreviewContainer"):
                   source.index("extension NotesApp {")]
Path(sys.argv[1], "Container.swift").write_text("import Cocoa\nimport WebKit\n" + container)
PY
cp docs/qa/profile-settings-correction/reading/horizontal-compositor/probe-main.swift "$scratch/main.swift"
(cd "$scratch" && xcrun swiftc main.swift Container.swift -framework Cocoa -framework WebKit -o probe && ./probe)
```

With fixed right edge, a shown pane x=295/w=860 and hidden pane
x=19/w=1136 reproduce the same *mechanism*: old full-pane CSS centering
produces a projected stale-pixel residual of **138 pt** on every direction
(hide 69→207, show 483→345). The production native container yields **0.00
pt** on all 32 transitions across comfortable width at 50%, 100%, 150% and
full width at 100%; the projected prior-pixel X and actual settled DOM X
are the same target. Direct native wheel delivery to the leading gutter
moves WebKit scrollY from 0 to 300 and invokes the input ownership callback.

The probe measures actual native frames and actual WebKit DOM positions,
including the old backing pixels' projected position under the new
native frame. It is **not** a physical compositor recording. The owner
recording provides the physical before evidence. No new physical desktop
capture was made by the off-screen probe.

The integrated `Tests/ReadingLibraryResize/main.swift` adds short-note
regressions for both directions and multiple zooms, real titlebar library
commands, exact before/target/final global-X comparisons, source/render
generation, right scroll-thumb placement and gutter input. This is in
addition to the existing long-note/semantic-anchor/navigation suite.
Integrated result is recorded separately when its coordinated full run
finishes.

## Интеграционная проверка приложения (27.12, 01:02)

Нативный harness `Tests/ReadingLibraryResize/main.swift` собран вместе со всеми исходниками приложения и запущен на синтетических документах. [Полный вывод: 192/192 PASS](integrated-reading-result.txt). Измерены 52 коротких hide/show-перехода через настоящий sidebar control: projected старого backing и итоговый DOM совпадают с ожидаемой глобальной координатой (максимум 0.0 pt); проверены 50%, 100%, 150%, readable/full, отсутствие повторной загрузки, правая полоса прокрутки и wheel из левого нативного поля. Вертикальные anchor-регрессии, 40 повторных циклов, поздний размер элемента, переходы и исходный Markdown также подтверждены. Физический 60-fps захват экрана после исправления не выполнялся; синтетический тест не выдаётся за пользовательскую видеозапись. Последующие изменения общего scrollbar требуют повторной связанной проверки.
