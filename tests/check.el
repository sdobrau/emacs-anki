;;; check.el --- Integration checks for emacs-anki -*- lexical-binding: t; -*-

;;; Commentary:

;; `emacs-anki.el' is the single implementation file.  These checks cover the
;; public `emacs-anki-*' interface and the legacy aliases kept for older
;; configurations.
;;
;; Run from the checkout root:
;;
;;   emacs --batch -L . -l tests/check.el

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'emacs-anki)

(unless (featurep 'emacs-anki)
  (error "emacs-anki was not provided"))

;; The legacy timer name is an alias for the canonical timer mode.
(unless (eq (indirect-function 'emacs-anki-mode)
            (indirect-function 'emacs-anki-timer-mode))
  (error "emacs-anki-mode does not delegate to emacs-anki-timer-mode"))
(unless (eq (indirect-variable 'emacs-anki-mode)
            (indirect-variable 'emacs-anki-timer-mode))
  (error "emacs-anki-mode variable does not alias emacs-anki-timer-mode"))

;; Older command names remain aliases, not copies.
(dolist (pair '((emacs-anki-review-now . emacs-anki-now)))
  (unless (eq (indirect-function (car pair))
              (indirect-function (cdr pair)))
    (error "%s does not delegate to %s" (car pair) (cdr pair))))

;; The legacy settings map onto the canonical options.
(let ((emacs-anki-interval 1))
  (unless (= emacs-anki-timer-interval 1)
    (error "emacs-anki-interval does not alias emacs-anki-timer-interval")))
(let ((emacs-anki-frame-width 61))
  (unless (= emacs-anki-side-window-width 61)
    (error "emacs-anki-frame-width does not alias the review width")))
(let ((emacs-anki-frame-max-height 12))
  (unless (= emacs-anki-side-window-height 12)
    (error "emacs-anki-frame-max-height does not alias the review height")))
(let ((emacs-anki-key "secret"))
  (unless (equal emacs-anki-api-key "secret")
    (error "emacs-anki-key does not alias emacs-anki-api-key")))
(let ((emacs-anki-connect-timeout 7))
  (unless (= emacs-anki-timeout 7)
    (error "emacs-anki-connect-timeout does not alias emacs-anki-timeout")))

;; All four old side values are accepted, including the bottom side that the
;; old child-frame front end supported.
(dolist (side '(right left top bottom))
  (let ((emacs-anki-side side))
    (let ((action (emacs-anki--side-window-action)))
      (unless (eq (alist-get 'side action) side)
        (error "side %s was not passed to display-buffer" side))
      (if (memq side '(left right))
          (unless (assq 'window-width action)
            (error "side %s did not request a width" side))
        (unless (assq 'window-height action)
          (error "side %s did not request a height" side))))))

;; A timer-opened popup must use the library's popup entry point.
(let ((requested nil))
  (cl-letf (((symbol-function 'emacs-anki--review-visible-p)
             (lambda () nil))
            ((symbol-function 'emacs-anki-popup)
             (lambda (&optional timer) (setq requested timer))))
    (emacs-anki--on-timer))
  (unless (eq requested t)
    (error "timer did not ask emacs-anki for a timer popup")))

;; Starting and stopping the timer goes through the library implementation.
(let ((started 0)
      (stopped 0))
  (cl-letf (((symbol-function 'emacs-anki--start-timer)
             (lambda () (cl-incf started)))
            ((symbol-function 'emacs-anki--stop-timer)
             (lambda () (cl-incf stopped))))
    (unwind-protect
        (progn
          (emacs-anki-mode 1)
          (unless emacs-anki-mode
            (error "emacs-anki-mode did not turn on"))
          (unless (= started 1)
            (error "emacs-anki-mode did not start the library timer")))
      (emacs-anki-mode -1)))
  (unless (= stopped 1)
    (error "emacs-anki-mode did not stop the library timer")))

;; The review keys come from emacs-anki-review-mode-map.
(dolist (binding '(("SPC" . emacs-anki-show-answer)
                   ("1" . emacs-anki-again)
                   ("2" . emacs-anki-hard)
                   ("3" . emacs-anki-good)
                   ("4" . emacs-anki-easy)
                   ("q" . emacs-anki-dismiss)
                   ("g" . emacs-anki-refresh)))
  (let ((key (car binding))
        (command (cdr binding)))
    (unless (eq (lookup-key emacs-anki-review-mode-map (kbd key)) command)
      (error "key %s is bound to %S, expected %S"
             key (lookup-key emacs-anki-review-mode-map (kbd key)) command))))

;; The old Python bridge is gone; these variables are inert leftovers so old
;; configurations do not signal `void-variable'.
(unless (null (locate-library "emacs_anki.py"))
  (error "an emacs_anki.py bridge is still on load-path"))
(unless (null emacs-anki-python-file)
  (error "the obsolete Python helper should not be configured"))
(unless (null emacs-anki-mute-audio)
  (error "the obsolete audio option should be inert"))
(unless (null emacs-anki-frame-min-height)
  (error "the obsolete frame-min-height option should be inert"))
(unless (null emacs-anki-close-on-focus-loss)
  (error "the obsolete focus-loss option should be inert"))

(princ "emacs-anki checks passed\n")
;;; check.el ends here
