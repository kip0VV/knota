# Calendar hover & horizontal scrolling, 27.12

The user's screenshot showed three stale hover outlines. It is not stored in the repository. Investigation found 365 independent visible-rect tracking areas and repeated frame/accessibility work during scroll. A synthetic off-screen AppKit probe uses real ProfileHeatmapView, 365 native controls and real shared scrollbar; only activity/model data and surrounding palette dependencies are stubbed. No app activation, visible window, personal document or real profile.

Before the focused scroll change, four actual synthetic precise NSEvents (dx=35, dy=0) delegated to super left horizontal clip x=276 unchanged. After direct clamp-and-apply of native pixel deltas: x=276→136, exactly 4×35 pt, no custom animation. Only one viewport tracker owns hover, no cell-owned hover tracking. Actual A→B→outside replaces/clears owner; scrolling clears/suppresses and settles with no owner. All 365 NSButton instances are retained; real thin thumb drag changes clip origin; annual metric is AX static text. [14/14 actual probe checks](probe-result.txt).

This probe establishes the mechanism and verifies the off-screen component; physical trackpad/compositor timing and integrated foreground tests remain separate requirements.
