;;; emacs-anki-integration.el --- AnkiConnect integration test -*- lexical-binding: t; -*-

;;; Commentary:

;; Runs against a live Anki instance with AnkiConnect and a seeded deck.
;; Normally launched by tests/integration.sh, which sets:
;;
;;   EMACS_ANKI_TEST_URL   AnkiConnect endpoint
;;   EMACS_ANKI_TEST_DECK  deck containing the seeded new cards

;;; Code:

(require 'emacs-anki)

(defun emacs-anki-integration--assert (condition format-string &rest args)
  "Signal an error unless CONDITION is non-nil."
  (unless condition
    (error "integration check failed: %s" (apply #'format format-string args))))

(let ((url (or (getenv "EMACS_ANKI_TEST_URL")
               "http://127.0.0.1:8765"))
      (deck (getenv "EMACS_ANKI_TEST_DECK")))
  (emacs-anki-integration--assert
   (and deck (not (string-empty-p deck)))
   "EMACS_ANKI_TEST_DECK is not set")
  (setq emacs-anki-url url
        emacs-anki-deck nil
        emacs-anki-query (format "deck:\"%s\"" deck)
        emacs-anki-auto-refill t
        emacs-anki-render-images nil)

  (emacs-anki-integration--assert
   (= (emacs-anki--request "version") 6)
   "unexpected AnkiConnect version from %s" url)
  (let ((media (emacs-anki--media-directory)))
    (emacs-anki-integration--assert
     (and (stringp media) (not (string-empty-p media)))
     "getMediaDirPath returned %S" media))

  (with-temp-buffer
    (emacs-anki-review-mode)
    (emacs-anki--start-session)
    (emacs-anki-integration--assert
     (= emacs-anki--total 2)
     "expected 2 cards in deck %s, got %s" deck emacs-anki--total)
    (emacs-anki-integration--assert
     emacs-anki--card
     "start-session did not load a card")
    (emacs-anki-integration--assert
     (string-match-p "Integration Question" (buffer-string))
     "rendered question missing from review buffer")
    (emacs-anki-integration--assert
     (not (string-match-p "Integration Answer" (buffer-string)))
     "answer was visible before SPC")

    (emacs-anki-show-answer)
    (emacs-anki-integration--assert
     (string-match-p "Integration Answer" (buffer-string))
     "answer missing after show-answer")
    (emacs-anki-integration--assert
     (string-match-p "\\[1\\] Again" (buffer-string))
     "rating buttons missing after show-answer")

    ;; Answer the first card Good, then the second Easy.
    (emacs-anki-good)
    (emacs-anki-integration--assert
     (= emacs-anki--reviewed 1)
     "expected one reviewed card, got %s" emacs-anki--reviewed)
    (emacs-anki-integration--assert
     emacs-anki--card
     "queue did not advance to the second card")
    (emacs-anki-easy)
    (emacs-anki-integration--assert
     (= emacs-anki--reviewed 2)
     "expected two reviewed cards, got %s" emacs-anki--reviewed)
    (emacs-anki-integration--assert
     (null emacs-anki--card)
     "card still present after reviewing the whole queue")
    (emacs-anki-integration--assert
     (string-match-p "Review complete" (buffer-string))
     "completion message missing"))

  ;; Verify Anki actually rescheduled both cards out of the new queue.
  (let ((remaining (emacs-anki--request
                    "findCards"
                    `((query . ,(format "deck:\"%s\" is:new" deck))))))
    (emacs-anki-integration--assert
     (null remaining)
     "cards still new after review: %S" remaining))

  (princ "emacs-anki integration checks passed\n"))

(provide 'emacs-anki-integration)
;;; emacs-anki-integration.el ends here
