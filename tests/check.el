;;; check.el --- Integration checks for emacs-anki -*- lexical-binding: t; -*-

;;; Commentary:

;; `emacs-anki.el' is the single implementation file.  These checks cover the
;; public `emacs-anki-*' interface.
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

;; All four side values are accepted.
(dolist (side '(right left top bottom))
  (let ((emacs-anki-side-window-side side))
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
          (emacs-anki-timer-mode 1)
          (unless emacs-anki-timer-mode
            (error "emacs-anki-timer-mode did not turn on"))
          (unless (= started 1)
            (error "emacs-anki-timer-mode did not start the library timer")))
      (emacs-anki-timer-mode -1)))
  (unless (= stopped 1)
    (error "emacs-anki-timer-mode did not stop the library timer")))

;; The review keys come from emacs-anki-review-mode-map.
(dolist (binding '(("SPC" . emacs-anki-show-answer)
                   ("1" . emacs-anki-again)
                   ("2" . emacs-anki-hard)
                   ("3" . emacs-anki-good)
                   ("4" . emacs-anki-easy)
                   ("s" . emacs-anki-suspend)
                   ("q" . emacs-anki-dismiss)
                   ("g" . emacs-anki-refresh)))
  (let ((key (car binding))
        (command (cdr binding)))
    (unless (eq (lookup-key emacs-anki-review-mode-map (kbd key)) command)
      (error "key %s is bound to %S, expected %S"
             key (lookup-key emacs-anki-review-mode-map (kbd key)) command))))

(unless (null (locate-library "emacs_anki.py"))
  (error "an emacs_anki.py bridge is still on load-path"))

(princ "emacs-anki checks passed\n")
;;; check.el ends here
