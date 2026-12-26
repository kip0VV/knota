# Global pointer dismissal, 27.12 02:02

This evidence is from isolated native QA, not user notes or the installed application.

- The current full native production build succeeded.
- ProfilePresentation: 312 successful assertions, including generic focus in an unrelated native panel, thumb and field editor, two calendar themes, separate selected-detail state, pointer-exit inspection and real outside pointer events.
- The inactive standalone accessory process cannot track a physical click on NSButton; the test feeds its native window-coordinate pointer event through the shared coordinator and dispatches the control action. Outside dismissal itself is sent via NSApp.sendEvent. No model assignment substitutes for selected state. The normal settings click is dispatched through NSApp.sendEvent in both themes and retains the actual selected value plus keyboard arrow behavior.
- Targeted Settings pass 603 seed + 46 cold; the full geometry sweep is not claimed. Exact new build opened as isolated demo.
- The calendar captures below show the actual dark and light native annual presentation; they are not consecutive before/after frames of one click. Manual user review and full latest CI remain outstanding.

[Results](result.txt)
