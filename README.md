# emacs-anki

A self-contained Anki review package for Emacs.  It talks to
[AnkiConnect](https://ankiweb.net/shared/info/2055492159), renders cards with
Emacs's built-in `shr`, submits ratings straight to Anki's scheduler, and can
pop up a review on a timer.

Everything lives in [`emacs-anki.el`](emacs-anki.el): the review buffer, the
timer/side-window UI, and the AnkiConnect client.  There is no Python helper
and no separate library checkout.

## Requirements

- Anki Desktop with the
  [AnkiConnect](https://ankiweb.net/shared/info/2055492159) add-on installed
  and enabled
- Emacs 27.1 or newer

Anki must be running while you review.  AnkiConnect listens on
`http://127.0.0.1:8765` by default.

## Setup

Put this directory on `load-path` and require the package:

```elisp
(add-to-list 'load-path "~/.emacs.d/lib/emacs-anki")
(require 'emacs-anki)

(setq emacs-anki-deck "Default")       ; nil reviews all decks
(setq emacs-anki-timer-interval 15)    ; minutes

(emacs-anki-timer-mode 1)              ; periodic popups
```

The first timer popup appears after `emacs-anki-timer-interval` minutes.  Use
`M-x emacs-anki-now` to review immediately, or
`M-x emacs-anki-start` for a dedicated full review buffer.

With `use-package`:

```elisp
(use-package emacs-anki
  :load-path "~/.emacs.d/lib/emacs-anki"
  :custom
  (emacs-anki-deck "Default")
  (emacs-anki-timer-interval 15)
  :bind (("C-c a r" . emacs-anki-now)
         ("C-c a s" . emacs-anki-start))
  :config
  (emacs-anki-timer-mode 1))
```

`C-u M-x emacs-anki-start` prompts for a deck for that session only.  `RET`
at the prompt means all decks.

### Choosing the deck interactively

```text
M-x emacs-anki-set-deck
```

This asks AnkiConnect for the live deck list and prompts with completion.  It
updates `emacs-anki-deck` for the current Emacs session.  Use a prefix
argument to persist the choice through Customize.

## Using the review UI

In a timer popup the card is shown in a side window and selected so the review
keys work directly.  The dedicated buffer uses the same keys.

| Key         | Action                                      |
| ----------- | ------------------------------------------- |
| `SPC`/`RET` | Reveal the answer (optional)                |
| `1`         | Again                                       |
| `2`         | Hard                                        |
| `3`         | Good                                        |
| `4`         | Easy                                        |
| `s`         | Suspend the current card                    |
| `g`         | Rebuild the queue and restart the session   |
| `C-v`/`M-v` | Scroll a long card                          |
| `q`         | Dismiss the review                          |

Ratings work from the question side.  If
`emacs-anki-require-answer-reveal` is non-nil, the rating keys are rejected
until `SPC` has revealed the answer.  Pressing `s` suspends the current card
in Anki and advances to the next one.

`M-x emacs-anki-now` displays the review in a side window immediately.
`M-x emacs-anki-timer-mode` starts a repeating timer.  When it fires, Emacs
opens the same side window, unless a review is already visible or the
minibuffer is active.  By default a timer-opened review closes after one
answer; manually opened reviews continue to the next card.

Choose the side with `emacs-anki-side-window-side`, which can be `right` (the
default), `left`, `top`, or `bottom`:

```elisp
(setq emacs-anki-side-window-side 'bottom)
```

Left and right side windows use `emacs-anki-side-window-width`; top and bottom
side windows grow to fit their contents up to
`emacs-anki-side-window-height` and never shrink while open.

## Options

The options use the `emacs-anki-` prefix.

| Variable | Default | Meaning |
| --- | --- | --- |
| `emacs-anki-url` | `"http://127.0.0.1:8765"` | AnkiConnect endpoint |
| `emacs-anki-api-key` | `nil` | Key, if AnkiConnect requires one |
| `emacs-anki-deck` | `nil` | Deck name, or `nil` for all decks |
| `emacs-anki-query` | `"is:due"` | Anki search used to build the queue |
| `emacs-anki-timeout` | `10` | Seconds to wait for AnkiConnect |
| `emacs-anki-auto-refill` | `t` | Search again when the queue empties |
| `emacs-anki-render-images` | `t` | Render images from the media folder |
| `emacs-anki-require-answer-reveal` | `nil` | Require `SPC` before rating |
| `emacs-anki-timer-interval` | `15` | Minutes between timer popups |
| `emacs-anki-close-after-timer-review` | `t` | Close after one timer-reviewed card |
| `emacs-anki-side-window-side` | `'right` | Popup side: `right`, `left`, `top`, `bottom` |
| `emacs-anki-side-window-width` | `60` | Popup width in columns (left/right) |
| `emacs-anki-side-window-height` | `20` | Maximum popup height (top/bottom) |
| `emacs-anki-focus-on-popup` | `t` | Select the popup automatically |
| `emacs-anki-skip-during-minibuffer` | `t` | Do not pop up while the minibuffer is active |

## Tests

```sh
make test
make compile
```

The test target runs the ERT suite in `tests/emacs-anki-test.el` and the
interface checks in `tests/check.el`.

`make integration` runs the package against a real Anki instance with
AnkiConnect and a temporary deck/cards.  See `tests/integration.sh`.
