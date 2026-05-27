# FEATURE: ChatInputView — Shift+Return inserts newline (don't submit)

**Status:** draft (not yet a GH issue)
**Touches:** `macMLX/macMLX/Views/Chat/ChatInputView.swift:108-122`
**Cross-refs:** none

---

## Problem

The chat composer is a SwiftUI `TextField(axis: .vertical)` (lines
108–114) with `.onSubmit { if canSend { onSend() } }` wired to plain
Return (line 119–121). The Send button also has
`.keyboardShortcut(.return, modifiers: .command)` (line 145) for
Cmd+Return.

**Symptom:** Both `Return` and `Shift+Return` submit the prompt.
There's no way to insert a literal newline in a chat message
without falling back to `Option+Return` (SwiftUI's default
newline-insert combo on macOS 14+), which most users don't
discover.

**Why this is wrong:** every other chat-shaped LLM UI on the
planet — ChatGPT, Claude.ai, LM Studio, Discord, Slack, iMessage,
Signal — uses `Shift+Return` for newline and `Return` for submit.
Mac-MLX's current behaviour:

| Key combo | Mac-MLX today | What users expect |
|---|---|---|
| `Return` | submit | submit |
| `Shift+Return` | submit (bug — same code path as Return) | insert `\n` |
| `Option+Return` | insert `\n` (SwiftUI default) | (usually unmapped) |
| `Cmd+Return` | submit (explicit `keyboardShortcut`) | submit |

## Why the obvious fixes don't work

- **Remove `.onSubmit`, rely on Cmd+Return only.** Loses the
  bare-Return-submits ergonomic that 95% of chat input flows rely
  on.
- **`.onKeyPress(.return, phases: .down) { press in … }`** detects
  Shift+Return correctly but **cannot insert a `\n` at the
  cursor** — the SwiftUI TextField binding only exposes the full
  `text: $text` string, not the cursor position. Replacing `text`
  blows the selection and pastes the newline at the end of the
  buffer, not where the cursor was. So this approach can only
  *suppress* submit on Shift+Return without giving the user the
  newline they wanted.
- **`submitLabel(.send)` + manual handling** — same cursor-access
  problem; doesn't actually change keyboard behaviour on macOS.

## The fix that works

Wrap an `NSTextView` in an `NSViewRepresentable`. Lets us own the
`keyDown(with:)` flow:

- Plain Return → call `onSend` (when `canSend`).
- Shift+Return → `super.keyDown(...)` (i.e. let NSTextView
  insert `\n` at the cursor, which it does natively).
- Cmd+Return → call `onSend` (mirror current behaviour).
- Option+Return → keep as additional newline-insert path for
  muscle-memory compatibility.

Skeleton:

```swift
struct ChatInputTextView: NSViewRepresentable {
    @Binding var text: String
    var isEnabled: Bool
    var onSubmit: () -> Void

    func makeNSView(context: Context) -> NSScrollView { … }

    func updateNSView(_ scrollView: NSScrollView, context: Context) { … }

    class Coordinator: NSObject, NSTextViewDelegate {
        func textView(
            _ textView: NSTextView,
            doCommandBy selector: Selector
        ) -> Bool {
            // insertNewline: is the Return-without-modifier case
            // (NSTextView routes Shift+Return to insertNewlineIgnoringFieldEditor:).
            if selector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true   // we handled it; don't insert \n
            }
            return false      // let the system handle everything else
        }
    }
}
```

(Exact wiring depends on the existing autogrow logic the current
TextField provides — `lineLimit(1...5)` — which needs to be
re-implemented manually on the NSScrollView. Standard pattern;
no novel work.)

## Scope

In:
- Replace the `TextField` at `ChatInputView.swift:108-114` with the
  new `NSViewRepresentable` wrapper.
- Preserve all existing behaviours: placeholder text, `.disabled`
  state, font, multi-line vertical autogrow (1-5 lines), the
  Cmd+Return shortcut, and the focused/unfocused styling.
- Wire `onSubmit` callback equivalent to today's `.onSubmit { … }`.

Out (separate ticket if pursued):
- Rich-text input (markdown rendering as you type, slash-command
  popups, etc.) — out of scope, keep this minimal.
- IME / dead-key handling beyond what NSTextView gives natively.
- Drag-and-drop image attach (already exists via paperclip button).

## Acceptance

1. Plain `Return` submits when `canSend` (no regression).
2. `Shift+Return` inserts `\n` at the cursor; does **not** submit.
3. `Cmd+Return` submits (no regression).
4. `Option+Return` still inserts a newline (don't accidentally
   suppress).
5. Cursor position preserved after newline insertion — typing
   continues where you left off, not jumped to end of buffer.
6. Multi-line autogrow still works: composer expands up to ~5
   lines, scrolls thereafter.
7. `xcodebuild` clean on macMLX scheme.

## Risks

- **Autogrow re-implementation.** SwiftUI's `lineLimit(1...5)` does
  this for free; an NSTextView-backed version has to measure
  content and resize the scroll view manually. Standard but a
  fiddle.
- **Focus-ring / hover styles.** The current `TextField` inherits
  SwiftUI Form / chrome styling; an NSTextView won't unless
  matched explicitly.
- **VoiceOver / accessibility.** TextField has good defaults;
  ensure the NSTextView path sets `setAccessibilityRole`,
  `setAccessibilityValue`, and the placeholder string.

## Time / effort estimate

**Small.** ~150 lines of `NSViewRepresentable`, one short
integration test (build + launch, type a few messages with each
modifier combo). Half a day with the styling polish.
