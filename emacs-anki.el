;;; emacs-anki.el --- Review Anki cards from Emacs -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: sdobrau
;; Version: 1.0.0
;; Package-Requires: ((emacs "27.1"))
;; Keywords: tools, convenience
;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; A self-contained Anki review package that talks to AnkiConnect directly.
;; It includes the review buffer and the periodic side-window timer.
;;
;; Install AnkiConnect in Anki, then:
;;
;;   (require 'emacs-anki)
;;   (setq emacs-anki-deck "Default")    ; optional; nil reviews all decks
;;   (emacs-anki-timer-mode 1)           ; pop up every interval
;;   M-x emacs-anki-now                  ; pop up immediately
;;   M-x emacs-anki-start                ; full dedicated review buffer
;;
;; Press 1/2/3/4 to rate the card Again/Hard/Good/Easy.  SPC reveals the
;; answer first if you want to see it.  The queue is refreshed with g and
;; the review is closed with q.

;;; Code:

(require 'button)
(require 'json)
(require 'seq)
(require 'shr)
(require 'subr-x)
(require 'url)

(defgroup emacs-anki nil
  "Review Anki cards from Emacs with AnkiConnect."
  :group 'tools
  :prefix "emacs-anki-")

(defcustom emacs-anki-url "http://127.0.0.1:8765"
  "Base URL of the AnkiConnect HTTP endpoint."
  :type 'string)

(defcustom emacs-anki-api-key nil
  "AnkiConnect API key, if one is configured in AnkiConnect.
Leave this nil when AnkiConnect does not require a key."
  :type '(choice (const :tag "No key" nil) string))

(defcustom emacs-anki-deck nil
  "Deck to review.
When nil, cards from every deck matching `emacs-anki-query' are
reviewed.  A prefix argument to `emacs-anki-start' prompts for a
deck instead."
  :type '(choice (const :tag "All decks" nil) string))

(defcustom emacs-anki-query "is:due"
  "Anki search used to build the review queue.
The search is passed to Anki's `findCards' action.  The default
keeps the interface to cards Anki considers due.  Set this to
something like \"(is:due OR is:new)\" to include new cards as
well, or add other Anki search terms to narrow the queue."
  :type 'string)

(defcustom emacs-anki-timeout 10
  "Seconds to wait for a response from AnkiConnect."
  :type 'number)

(defcustom emacs-anki-auto-refill t
  "Whether to search for more due cards when the queue runs out.
This makes cards answered Again reappear automatically once they
are due again."
  :type 'boolean)

(defcustom emacs-anki-render-images t
  "Whether to render images from Anki's media folder."
  :type 'boolean)

(defcustom emacs-anki-require-answer-reveal nil
  "Whether rating requires revealing the answer first.
When nil, the rating keys work directly from the question side.
Set this to t for Anki-like behavior where 1-4 are rejected until
`SPC' has revealed the answer."
  :type 'boolean)

(defun emacs-anki--set-timer-interval (symbol value)
  "Set SYMBOL to VALUE and restart the timer when the mode is active."
  (unless (and (numberp value) (> value 0))
    (user-error "`%s' must be a positive number" symbol))
  (set-default symbol value)
  (when (and (boundp 'emacs-anki-timer-mode) emacs-anki-timer-mode)
    (emacs-anki--start-timer)))

(defcustom emacs-anki-timer-interval 15
  "Minutes between automatic review popups.
The first popup appears one interval after `emacs-anki-timer-mode'
is enabled."
  :type 'number
  :set #'emacs-anki--set-timer-interval)

(defcustom emacs-anki-close-after-timer-review t
  "Whether a timer-opened side window closes after one answer.
When nil, a timer-opened review continues through the queue just
like `emacs-anki-now'.  Manually opened reviews always continue."
  :type 'boolean)

(defcustom emacs-anki-side-window-side 'right
  "Side of the frame used for timer review popups.
Left and right popups use `emacs-anki-side-window-width'.  Top and
bottom popups fit their contents up to `emacs-anki-side-window-height'."
  :type '(choice (const :tag "Right" right)
                 (const :tag "Left" left)
                 (const :tag "Top" top)
                 (const :tag "Bottom" bottom)))

(defcustom emacs-anki-side-window-width 60
  "Width in columns of the timer review side window.
This applies when `emacs-anki-side-window-side' is `left' or `right'."
  :type 'integer)

(defcustom emacs-anki-side-window-height 20
  "Maximum height in lines of a top or bottom review side window.
The window grows to fit its contents up to this height, but never
shrinks below its current height while it is open."
  :type 'integer)

(defcustom emacs-anki-focus-on-popup t
  "Whether a timer-opened side window should take keyboard focus.
When nil, the popup appears without moving the selected window;
click or select it before using the review keys."
  :type 'boolean)

(defcustom emacs-anki-skip-during-minibuffer t
  "Whether to skip a timer popup while the minibuffer is active."
  :type 'boolean)

(defconst emacs-anki--buffer-name "*Anki Review*"
  "Name of the review buffer.")

(defvar-local emacs-anki--card nil
  "The card record currently being displayed.")

(defvar-local emacs-anki--queue nil
  "Card IDs waiting to be shown.")

(defvar-local emacs-anki--reviewed 0
  "Number of cards answered in this session.")

(defvar-local emacs-anki--total 0
  "Number of cards in this session, including refills.")

(defvar-local emacs-anki--answer-shown nil
  "Non-nil when the current card's answer is visible.")

(defvar-local emacs-anki--media-dir nil
  "Anki's media directory, used to resolve relative image paths.")

(defvar-local emacs-anki--answered-ids nil
  "Hash table of card IDs answered during this session.")

(defvar-local emacs-anki--failed-ids nil
  "Hash table of card IDs whose details could not be loaded.")

(defvar-local emacs-anki--suspended-ids nil
  "Hash table of card IDs suspended during this session.")

(defvar-local emacs-anki--suspended 0
  "Number of cards suspended in this session.")

(defvar-local emacs-anki--last-error nil
  "Most recent error message to display in the review buffer.")

(defvar emacs-anki--timer nil
  "Repeating timer used by `emacs-anki-timer-mode'.")

(defvar emacs-anki--side-window nil
  "Window used for a timer or side-window review, if any.")

(defvar emacs-anki--timer-review nil
  "Non-nil when the active review was opened by the timer.")

(defface emacs-anki-title-face
  '((t :inherit bold :height 1.1))
  "Face for the review buffer title.")

(defface emacs-anki-deck-face
  '((t :inherit font-lock-constant-face))
  "Face for the deck name.")

(defface emacs-anki-section-face
  '((t :inherit bold))
  "Face for QUESTION and ANSWER headings.")

(defface emacs-anki-meta-face
  '((t :inherit shadow))
  "Face for secondary information.")

(defface emacs-anki-key-face
  '((t :inherit bold))
  "Face for key hints.")

(defface emacs-anki-button-face
  '((t :inherit button))
  "Face for rating buttons.")

(defface emacs-anki-again-face
  '((t :inherit error))
  "Face for the Again rating.")

(defface emacs-anki-hard-face
  '((t :inherit warning))
  "Face for the Hard rating.")

(defface emacs-anki-good-face
  '((t :inherit success))
  "Face for the Good rating.")

(defface emacs-anki-easy-face
  '((t :inherit font-lock-keyword-face))
  "Face for the Easy rating.")

(defface emacs-anki-error-face
  '((t :inherit error :weight bold))
  "Face for connection errors.")

(defconst emacs-anki--ratings
  '((1 "Again" emacs-anki-again-face)
    (2 "Hard"  emacs-anki-hard-face)
    (3 "Good"  emacs-anki-good-face)
    (4 "Easy"  emacs-anki-easy-face))
  "Ratings accepted by Anki, with their display names and faces.")

(defun emacs-anki--empty-object ()
  "Return an empty JSON object."
  (make-hash-table :test #'equal))

(defun emacs-anki--fail (format-string &rest args)
  "Signal an error described by FORMAT-STRING and ARGS."
  (signal 'error (list (apply #'format format-string args))))

(defun emacs-anki--escape-search (string)
  "Escape STRING for use inside a quoted Anki search term."
  (mapconcat (lambda (char)
               (cond
                ((memq char '(?\" ?\\))
                 (concat "\\" (char-to-string char)))
                ((or (< char 32) (= char 127))
                 " ")
                (t
                 (char-to-string char))))
             (string-to-list string)
             ""))

(defun emacs-anki--search-query ()
  "Return the Anki search query for this session."
  (let ((query (string-trim (or emacs-anki-query "")))
        (deck (and (stringp emacs-anki-deck)
                   (string-trim emacs-anki-deck))))
    (when (string-empty-p query)
      (emacs-anki--fail "`emacs-anki-query' is empty"))
    (if (and deck (not (string-empty-p deck)))
        (format "deck:\"%s\" (%s)"
                (emacs-anki--escape-search deck)
                query)
      query)))

(defun emacs-anki--request (action &optional params)
  "Call AnkiConnect ACTION with PARAMS and return its result.
Signal an error on a connection, HTTP, or API error."
  (let* ((params (or params (emacs-anki--empty-object)))
         (payload (append `((action . ,action)
                            (version . 6)
                            (params . ,params))
                          (when emacs-anki-api-key
                            `((key . ,emacs-anki-api-key)))))
         (url-request-method "POST")
         (url-request-extra-headers
          '(("Content-Type" . "application/json")))
         (url-request-data (encode-coding-string (json-encode payload) 'utf-8))
         (url-show-status nil)
         (url-proxy-services nil)
         (response-buffer
          (condition-case err
              (url-retrieve-synchronously
               emacs-anki-url t t emacs-anki-timeout)
            (error
             (emacs-anki--fail "Could not contact AnkiConnect at %s: %s"
                                emacs-anki-url
                                (error-message-string err))))))
    (unless response-buffer
      (emacs-anki--fail "Timed out waiting for AnkiConnect at %s"
                         emacs-anki-url))
    (unwind-protect
        (with-current-buffer response-buffer
          (goto-char (point-min))
          (unless (re-search-forward "^HTTP/[0-9.]+ \\([0-9]+\\)" nil t)
            (emacs-anki--fail
             "Could not connect to AnkiConnect at %s (is Anki running with AnkiConnect enabled?)"
             emacs-anki-url))
          (let ((status (string-to-number (match-string 1))))
            (goto-char (point-min))
            (unless (re-search-forward "\r?\n\r?\n" nil t)
              (emacs-anki--fail "AnkiConnect returned an empty HTTP response"))
            (let* ((raw (buffer-substring-no-properties (point) (point-max)))
                   (body (if (multibyte-string-p raw)
                             raw
                           (decode-coding-string raw 'utf-8))))
              (when (/= status 200)
                (emacs-anki--fail "AnkiConnect returned HTTP %d%s"
                                   status
                                   (if (= status 401)
                                       " (check `emacs-anki-api-key')"
                                     "")))
              (let ((reply
                     (condition-case err
                         (json-parse-string body
                                            :object-type 'alist
                                            :array-type 'list
                                            :null-object nil
                                            :false-object :json-false)
                       (error
                        (emacs-anki--fail "Invalid JSON from AnkiConnect: %s"
                                           (error-message-string err))))))
                (let ((api-error (alist-get 'error reply)))
                  (when (and api-error (not (eq api-error :json-false)))
                    (emacs-anki--fail "AnkiConnect: %s" api-error)))
                (alist-get 'result reply)))))
      (when (buffer-live-p response-buffer)
        (kill-buffer response-buffer)))))

(defun emacs-anki--media-directory ()
  "Return Anki's media directory, or nil if it is unavailable."
  (condition-case nil
      (let ((directory (emacs-anki--request "getMediaDirPath")))
        (when (and (stringp directory) (not (string-empty-p directory)))
          (file-name-as-directory (expand-file-name directory))))
    (error nil)))

(defun emacs-anki--find-cards-with-query (query)
  "Return the card IDs matching QUERY."
  (let* ((params `((query . ,query)))
         (cards (emacs-anki--request "findCards" params)))
    (seq-filter #'integerp (append cards nil))))

(defun emacs-anki--find-cards ()
  "Return the card IDs matching the current search."
  (emacs-anki--find-cards-with-query (emacs-anki--search-query)))

(defun emacs-anki--card-info (card-id)
  "Return AnkiConnect's record for CARD-ID."
  (let* ((params `((cards . ,(vector card-id))))
         (cards (emacs-anki--request "cardsInfo" params))
         (card (car cards)))
    (unless (and card (alist-get 'cardId card))
      (emacs-anki--fail "Anki returned no information for card %s" card-id))
    card))

(defun emacs-anki--card-due-now-p (card)
  "Return non-nil when Anki considers CARD due now."
  (let ((queue (alist-get 'queue card))
        (due (alist-get 'due card)))
    (cond
     ((and (integerp queue) (memq queue '(1 3)) (numberp due))
      (<= due (+ (float-time) 1)))
     ((eql queue 0)
      t)
     (t nil))))

(defun emacs-anki--card-skipped-p (card-id)
  "Return non-nil when CARD-ID failed to load or was suspended."
  (or (and (hash-table-p emacs-anki--failed-ids)
           (gethash card-id emacs-anki--failed-ids))
      (and (hash-table-p emacs-anki--suspended-ids)
           (gethash card-id emacs-anki--suspended-ids))))

(defun emacs-anki--filter-refill-cards (cards)
  "Filter CARDS returned by a refill search.
Skip cards that failed to load, were suspended, and cards already
answered in this session unless Anki currently considers them due."
  (let* ((answered emacs-anki--answered-ids)
         (unanswered
          (seq-filter
           (lambda (card-id)
             (and (not (emacs-anki--card-skipped-p card-id))
                  (not (and (hash-table-p answered)
                            (gethash card-id answered)))))
           cards))
         (answered-candidates
          (seq-filter
           (lambda (card-id)
             (and (not (emacs-anki--card-skipped-p card-id))
                  (and (hash-table-p answered)
                       (gethash card-id answered))))
           cards)))
    (append unanswered
            (when answered-candidates
              (condition-case nil
                  (let* ((params `((cards . ,(vconcat answered-candidates))))
                         (infos (emacs-anki--request "cardsInfo" params)))
                    (seq-filter
                     (lambda (card-id)
                       (let ((card (seq-find
                                    (lambda (info)
                                      (eql (alist-get 'cardId info) card-id))
                                    infos)))
                         (and card (emacs-anki--card-due-now-p card))))
                     answered-candidates))
                (error nil))))))

(defun emacs-anki--refill-queue ()
  "Replace the queue with newly due cards.
Return non-nil when at least one card was found."
  (let ((cards (emacs-anki--filter-refill-cards (emacs-anki--find-cards))))
    (when cards
      (setq emacs-anki--queue cards
            emacs-anki--total (+ emacs-anki--reviewed (length cards)))
      t)))

(defun emacs-anki--advance ()
  "Show the next card, or a completion message when the queue is empty."
  (setq emacs-anki--answer-shown nil
        emacs-anki--last-error nil)
  (let ((done nil))
    (while (not done)
      (if (not emacs-anki--queue)
          (if (and emacs-anki-auto-refill
                   (> emacs-anki--reviewed 0)
                   (emacs-anki--refill-queue))
              nil
            (setq emacs-anki--card nil)
            (if (and emacs-anki--timer-review
                     (emacs-anki--side-window-live-p))
                (emacs-anki--close-side-window
                 (if (and (zerop emacs-anki--reviewed)
                          (zerop (if (hash-table-p emacs-anki--failed-ids)
                                     (hash-table-count emacs-anki--failed-ids)
                                   0)))
                     "No cards due."
                   "Review finished."))
              (emacs-anki--render))
            (setq done t))
        (let* ((card-id (pop emacs-anki--queue))
               (card (condition-case err
                         (emacs-anki--card-info card-id)
                       (error
                        (unless (hash-table-p emacs-anki--failed-ids)
                          (setq emacs-anki--failed-ids
                                (make-hash-table :test #'eql)))
                        (puthash card-id t emacs-anki--failed-ids)
                        (message "Skipping card %s: %s"
                                 card-id (error-message-string err))
                        nil))))
          (when card
            (setq emacs-anki--card card)
            (emacs-anki--render)
            (setq done t)))))))

(defun emacs-anki--window-width ()
  "Return a sensible width for rendering card HTML."
  (let ((window (get-buffer-window (current-buffer))))
    (if window
        (window-body-width window)
      80)))

(defun emacs-anki--html-to-text (html)
  "Strip HTML tags and decode common entities in HTML."
  (let ((text (replace-regexp-in-string "<br[^>]*>" "\n" html)))
    (setq text (replace-regexp-in-string "<[^>]+>" " " text))
    (setq text (replace-regexp-in-string "\\(?:&nbsp;\\|&#160;\\)" " " text))
    (setq text (replace-regexp-in-string "&lt;" "<" text))
    (setq text (replace-regexp-in-string "&gt;" ">" text))
    (setq text (replace-regexp-in-string "&quot;" "\"" text))
    (setq text (replace-regexp-in-string "&#39;\\|&apos;" "'" text))
    (setq text (replace-regexp-in-string "&amp;" "&" text))
    (string-trim (replace-regexp-in-string "[ \t]+" " " text))))

(defun emacs-anki--render-html (html)
  "Render card HTML to a string, preserving text properties."
  (if (or (null html) (string-empty-p (string-trim html)))
      ""
    (let ((width (emacs-anki--window-width)))
      (condition-case nil
          (let ((render-buffer (generate-new-buffer " *emacs-anki-html*")))
            (unwind-protect
                (with-current-buffer render-buffer
                  (let ((default-directory
                         (or emacs-anki--media-dir default-directory)))
                    (insert html)
                    (let ((dom (libxml-parse-html-region
                                (point-min) (point-max))))
                      (erase-buffer)
                      (let ((shr-width (max 40 (- width 2)))
                            ;; `shr-use-fonts' can introduce spurious line
                            ;; breaks between inline elements in some Emacs
                            ;; versions.  Bold/italic faces still work.
                            (shr-use-fonts nil)
                            (shr-inhibit-images (not emacs-anki-render-images))
                            (shr-blocked-images nil))
                        (shr-insert-document dom))))
                  (buffer-string))
              (kill-buffer render-buffer)))
        (error (emacs-anki--html-to-text html))))))

(defun emacs-anki--insert-html (html)
  "Insert rendered card HTML at point."
  (let ((rendered (emacs-anki--render-html html)))
    (if (string-empty-p rendered)
        (insert (propertize "(empty)" 'face 'emacs-anki-meta-face))
      (insert rendered))))

(defun emacs-anki--deck-label ()
  "Return a label for the deck being reviewed."
  (or (alist-get 'deckName emacs-anki--card)
      emacs-anki-deck
      "All decks"))

(defun emacs-anki--next-review-label (ease)
  "Return Anki's interval label for EASE, if available."
  (let ((labels (alist-get 'nextReviews emacs-anki--card)))
    (when (and labels (>= (length labels) ease))
      (seq-elt labels (1- ease)))))

(defun emacs-anki--insert-header ()
  "Insert the review buffer header."
  (insert (propertize "Anki Review" 'face 'emacs-anki-title-face)
          "  |  "
          (propertize (emacs-anki--deck-label) 'face 'emacs-anki-deck-face)
          "  |  "
          (propertize (format "%d/%d" emacs-anki--reviewed emacs-anki--total)
                      'face 'emacs-anki-meta-face)
          "\n"
          (make-string (min 72 (max 20 (- (emacs-anki--window-width) 2)))
                       ?-)
          "\n\n"))

(defun emacs-anki--insert-footer ()
  "Insert the footer with key hints."
  (insert "\n")
  (when emacs-anki--last-error
    (insert (propertize (format "Error: %s" emacs-anki--last-error)
                        'face 'emacs-anki-error-face)
            "\n"))
  (when (and emacs-anki--card
             (or emacs-anki--answer-shown
                 (not emacs-anki-require-answer-reveal)))
    (insert (propertize "1-4" 'face 'emacs-anki-key-face)
            (if emacs-anki--answer-shown
                " rate   "
              " rate blind   ")))
  (when emacs-anki--card
    (insert (propertize "s" 'face 'emacs-anki-key-face)
            " suspend   "))
  (insert (propertize "g" 'face 'emacs-anki-key-face) " refresh   "
          (propertize "q" 'face 'emacs-anki-key-face) " quit\n"))

(defun emacs-anki--insert-ratings ()
  "Insert the four rating buttons at point."
  (dolist (rating emacs-anki--ratings)
    (let* ((ease (nth 0 rating))
           (name (nth 1 rating))
           (face (nth 2 rating))
           (label (emacs-anki--next-review-label ease))
           (text (format "[%d] %s%s"
                         ease name
                         (if label (format " (%s)" label) ""))))
      (insert-text-button text
                          'action (lambda (_button)
                                    (emacs-anki--answer ease))
                          'follow-link t
                          'face face
                          'help-echo (format "Rate this card %s" name))
      (insert "   ")))
  (insert "\n"))

(defun emacs-anki--insert-completion ()
  "Insert a message explaining why there is no card to show."
  (let ((failed (if (hash-table-p emacs-anki--failed-ids)
                    (hash-table-count emacs-anki--failed-ids)
                  0)))
    (cond
     ((and (zerop emacs-anki--reviewed) (> failed 0))
      (insert (propertize
               (format "Could not load %d card%s from the current search."
                       failed (if (= failed 1) "" "s"))
               'face 'emacs-anki-error-face)
              "\n\n"
              "Press g to retry, or change `emacs-anki-deck' or "
              "`emacs-anki-query'.\n"))
     ((and (zerop emacs-anki--total) (zerop emacs-anki--reviewed))
      (insert (propertize "No cards match the current search."
                          'face 'emacs-anki-title-face)
              "\n\n")
      (insert "Query: "
              (propertize (condition-case nil
                              (emacs-anki--search-query)
                            (error "<invalid>"))
                          'face 'emacs-anki-meta-face)
              "\n\n"
              "Change `emacs-anki-deck' or `emacs-anki-query', "
              "then press g to try again.\n"))
     (t
      (let ((summary
             (if (> emacs-anki--suspended 0)
                 (format "%d card%s reviewed, %d suspended"
                         emacs-anki--reviewed
                         (if (= emacs-anki--reviewed 1) "" "s")
                         emacs-anki--suspended)
               (format "%d card%s reviewed"
                       emacs-anki--reviewed
                       (if (= emacs-anki--reviewed 1) "" "s")))))
        (insert (propertize (format "Review complete. %s." summary)
                            'face 'emacs-anki-title-face)
                "\n\n"))
      (when (> failed 0)
        (insert (format "Skipped %d card%s that could not be loaded.\n\n"
                        failed (if (= failed 1) "" "s"))))
      (insert "Press g to look for more due cards.\n")))))

(defun emacs-anki--render (&optional preserve-position)
  "Redraw the review buffer from the current state.
When PRESERVE-POSITION is non-nil, keep point and window start."
  (let* ((position (point))
         (window (get-buffer-window (current-buffer)))
         (start (and window (window-start window)))
         (inhibit-read-only t))
    (erase-buffer)
    (emacs-anki--insert-header)
    (if (not emacs-anki--card)
        (emacs-anki--insert-completion)
      (insert (propertize "QUESTION" 'face 'emacs-anki-section-face) "\n\n")
      (emacs-anki--insert-html (alist-get 'question emacs-anki--card))
      (insert "\n\n")
      (if emacs-anki--answer-shown
          (progn
            (insert (propertize "ANSWER" 'face 'emacs-anki-section-face)
                    "\n\n")
            (emacs-anki--insert-html (alist-get 'answer emacs-anki--card))
            (insert "\n\n")
            (emacs-anki--insert-ratings))
        (insert (propertize "SPC" 'face 'emacs-anki-key-face)
                " show answer\n")))
    (emacs-anki--insert-footer)
    (setq buffer-read-only t)
    (goto-char (if preserve-position
                   (min position (point-max))
                 (point-min)))
    (emacs-anki--refit-review-side-window)
    (when (and preserve-position window (window-live-p window))
      (set-window-start window (min (or start (point-min)) (point-max)) t))))

(defun emacs-anki--show-loading ()
  "Show a loading message in the review buffer."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert (propertize "Connecting to AnkiConnect..." 'face 'emacs-anki-meta-face)
            "\n")
    (setq buffer-read-only t)))

(defun emacs-anki--show-error (err)
  "Display ERR in the review buffer with a retry hint."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert (propertize "Anki Review: connection problem"
                        'face 'emacs-anki-error-face)
            "\n\n"
            (error-message-string err)
            "\n\n"
            "Endpoint: " emacs-anki-url "\n\n"
            "Make sure Anki is running with the AnkiConnect add-on enabled.  "
            "Press g to retry or q to quit.\n")
    (setq buffer-read-only t)
    (goto-char (point-min))))

(defun emacs-anki--start-session ()
  "Load a fresh queue and display its first card."
  (setq emacs-anki--card nil
        emacs-anki--queue nil
        emacs-anki--reviewed 0
        emacs-anki--total 0
        emacs-anki--answer-shown nil
        emacs-anki--media-dir nil
        emacs-anki--answered-ids (make-hash-table :test #'eql)
        emacs-anki--failed-ids (make-hash-table :test #'eql)
        emacs-anki--suspended-ids (make-hash-table :test #'eql)
        emacs-anki--suspended 0
        emacs-anki--last-error nil)
  (setq emacs-anki--queue (emacs-anki--find-cards)
        emacs-anki--total (length emacs-anki--queue)
        emacs-anki--media-dir (emacs-anki--media-directory))
  (emacs-anki--advance))

(defun emacs-anki--read-deck ()
  "Prompt for a deck name, returning nil for all decks."
  (let* ((decks (emacs-anki--request "deckNames"))
         (prompt (if (and (stringp emacs-anki-deck)
                          (not (string-empty-p emacs-anki-deck)))
                     (format "Deck (RET for all; current %s): "
                             emacs-anki-deck)
                   "Deck (RET for all): "))
         (choice (completing-read prompt decks nil nil)))
    (unless (or (null choice) (string-empty-p choice))
      choice)))

;;;###autoload
(defun emacs-anki-set-deck (&optional save)
  "Choose the deck to review.
With prefix argument SAVE, persist the choice through Customize.  If
a review is open, refresh it against the new deck."
  (interactive "P")
  (let ((choice (emacs-anki--read-deck)))
    (if save
        (customize-save-variable 'emacs-anki-deck choice)
      (setq emacs-anki-deck choice))
    (when (emacs-anki--review-visible-p)
      (emacs-anki-refresh))
    (message "Anki deck: %s%s"
             (or choice "All decks")
             (if save " (saved)" ""))))

;; ---------------------------------------------------------------------------
;; Side-window and timer reviews

(defun emacs-anki--side-window-live-p ()
  "Return non-nil when the tracked side window shows the review buffer."
  (and (window-live-p emacs-anki--side-window)
       (eq (window-buffer emacs-anki--side-window)
           (get-buffer emacs-anki--buffer-name))))

(defun emacs-anki--review-window ()
  "Return a window displaying the review buffer, if any."
  (or (and (emacs-anki--side-window-live-p)
           emacs-anki--side-window)
      (get-buffer-window emacs-anki--buffer-name)))

(defun emacs-anki--review-visible-p ()
  "Return non-nil when the review buffer is visible in a window."
  (let ((window (emacs-anki--review-window)))
    (and (window-live-p window) t)))

(defun emacs-anki--review-buffer ()
  "Return the live review buffer, if a review is active."
  (let ((window (emacs-anki--review-window)))
    (cond
     ((derived-mode-p 'emacs-anki-review-mode) (current-buffer))
     ((window-live-p window) (window-buffer window))
     (t nil))))

(defun emacs-anki--side-window-side ()
  "Return the configured side, falling back to `right' for bad values."
  (if (memq emacs-anki-side-window-side '(left right top bottom))
      emacs-anki-side-window-side
    'right))

(defun emacs-anki--side-window-action ()
  "Return the `display-buffer' action for the timer side window."
  (let ((side (emacs-anki--side-window-side)))
    `((display-buffer-in-side-window)
      (side . ,side)
      (slot . 0)
      ,@(if (memq side '(left right))
            `((window-width . ,(max 20 emacs-anki-side-window-width))
              (preserve-size . (t . nil)))
          `((window-height . ,(max 3 emacs-anki-side-window-height))
            (preserve-size . (nil . t)))))))

(defun emacs-anki--fit-side-window (window)
  "Fit WINDOW to its contents when it is a top or bottom side window.
The window may grow up to `emacs-anki-side-window-height', but never
shrinks below its current height."
  (when (and (window-live-p window)
             (memq (emacs-anki--side-window-side) '(top bottom)))
    (condition-case nil
        (let* ((current (window-total-height window))
               (max-height (max current
                                (max 3 emacs-anki-side-window-height)))
               (min-height (max current
                                (max 3 (min 5 emacs-anki-side-window-height)))))
          (fit-window-to-buffer window max-height min-height))
      (error nil))))

(defun emacs-anki--refit-review-side-window ()
  "Refit the tracked review side window after its contents change."
  (when (and (window-live-p emacs-anki--side-window)
             (eq (window-buffer emacs-anki--side-window) (current-buffer)))
    (emacs-anki--fit-side-window emacs-anki--side-window)))

(defun emacs-anki--display-side-window (&optional timer)
  "Show the review buffer in a side window.
TIMER non-nil marks this as a timer-opened review.  A timer review
closes after one answer when `emacs-anki-close-after-timer-review'
is non-nil."
  (let ((buffer (get-buffer-create emacs-anki--buffer-name))
        (window nil))
    (with-current-buffer buffer
      (unless (derived-mode-p 'emacs-anki-review-mode)
        (emacs-anki-review-mode))
      (setq emacs-anki--timer-review timer)
      (emacs-anki--show-loading))
    (setq window
          (condition-case nil
              (display-buffer buffer (emacs-anki--side-window-action))
            (error (display-buffer buffer))))
    (setq emacs-anki--side-window window)
    (when (and emacs-anki-focus-on-popup (window-live-p window))
      (select-window window)
      (when (display-graphic-p)
        (select-frame-set-input-focus (window-frame window))))
    (redisplay t)
    (with-current-buffer buffer
      (condition-case err
          (emacs-anki--start-session)
        (error
         (setq emacs-anki--timer-review timer)
         (if timer
             (progn
               (emacs-anki--close-side-window)
               (message "Anki review: %s" (error-message-string err)))
           (emacs-anki--show-error err)))))
    (when (window-live-p window)
      (emacs-anki--fit-side-window window))))

(defun emacs-anki--close-side-window (&optional message)
  "Close the tracked side window and optionally report MESSAGE."
  (let ((window emacs-anki--side-window))
    (setq emacs-anki--side-window nil
          emacs-anki--timer-review nil)
    (when (window-live-p window)
      (if (window-parameter window 'window-side)
          (condition-case nil
              (delete-window window)
            (error
             (when (window-live-p window)
               (with-selected-window window
                 (quit-window)))))
        ;; `display-buffer' fell back to an ordinary window.
        (with-selected-window window
          (quit-window))))
    (when message
      (message "Anki review: %s" message))))

(defun emacs-anki--focus-review-window ()
  "Focus the visible review window, returning non-nil on success."
  (let ((window (emacs-anki--review-window)))
    (when (window-live-p window)
      (select-window window)
      (when (display-graphic-p)
        (select-frame-set-input-focus (window-frame window)))
      t)))

;;;###autoload
(defun emacs-anki-popup (&optional timer)
  "Show the review in a side-window popup.
TIMER non-nil marks the popup as timer-opened, which lets
`emacs-anki-close-after-timer-review' close it after one answer.
This is the entry point used by the separate timer front end; it does
not start or stop a timer itself."
  (interactive)
  (if (emacs-anki--review-visible-p)
      (progn
        (emacs-anki--focus-review-window)
        (message "Anki review is already open"))
    (emacs-anki--display-side-window timer)))

;;;###autoload
(defun emacs-anki-now ()
  "Open a side-window review immediately.
This does not wait for `emacs-anki-timer-mode'.  The review keeps
showing cards until the queue is empty or `emacs-anki-dismiss' is
called."
  (interactive)
  (emacs-anki-popup nil))

;;;###autoload
(defun emacs-anki-dismiss ()
  "Close the current Anki review."
  (interactive)
  (cond
   ((emacs-anki--side-window-live-p)
    (emacs-anki--close-side-window)
    (emacs-anki--close-other-review-windows)
    (message "Anki review dismissed"))
   ((emacs-anki--review-window)
    (emacs-anki--close-other-review-windows)
    (message "Anki review dismissed"))
   (t
    (message "No Anki review is open"))))

(defun emacs-anki--close-other-review-windows ()
  "Close all remaining windows showing the review buffer."
  (let ((buffer (get-buffer emacs-anki--buffer-name)))
    (when buffer
      (dolist (window (get-buffer-window-list buffer nil t))
        (when (window-live-p window)
          (if (window-parameter window 'window-side)
              (condition-case nil
                  (delete-window window)
                (error
                 (when (window-live-p window)
                   (quit-window nil window))))
            (quit-window nil window)))))))

(defun emacs-anki--interval-seconds ()
  "Return the timer interval in seconds."
  (let ((minutes emacs-anki-timer-interval))
    (unless (and (numberp minutes) (> minutes 0))
      (user-error "`emacs-anki-timer-interval' must be a positive number"))
    (max 1 (round (* 60 (float minutes))))))

(defun emacs-anki--start-timer ()
  "Start or restart the periodic review timer."
  (emacs-anki--stop-timer)
  (let ((seconds (emacs-anki--interval-seconds)))
    (setq emacs-anki--timer
          (run-at-time seconds seconds #'emacs-anki--on-timer))))

(defun emacs-anki--stop-timer ()
  "Stop the periodic review timer."
  (when (timerp emacs-anki--timer)
    (cancel-timer emacs-anki--timer))
  (setq emacs-anki--timer nil))

(defun emacs-anki--on-timer ()
  "Open a timer review if no review is already visible."
  (unless (or (emacs-anki--review-visible-p)
              (and emacs-anki-skip-during-minibuffer
                   (active-minibuffer-window)))
    (condition-case err
        (emacs-anki-popup t)
      (error
       (message "Anki review: %s" (error-message-string err))))))

;;;###autoload
(define-minor-mode emacs-anki-timer-mode
  "Periodically show due Anki cards in a side window.

Anki must be running with AnkiConnect installed.  The first popup
appears after `emacs-anki-timer-interval' minutes; use
`M-x emacs-anki-now' to start one immediately."
  :global t
  :lighter nil
  :group 'emacs-anki
  (if emacs-anki-timer-mode
      (progn
        (emacs-anki--start-timer)
        (message "Anki review every %s minute(s); next popup at %s"
                 emacs-anki-timer-interval
                 (format-time-string
                  "%H:%M"
                  (time-add (current-time)
                            (seconds-to-time (emacs-anki--interval-seconds))))))
    (emacs-anki--stop-timer)))

;;;###autoload
(defun emacs-anki-start (&optional deck)
  "Start reviewing Anki cards.
With a prefix argument, prompt for DECK instead of using
`emacs-anki-deck'.  With no prefix argument, use
`emacs-anki-deck', or review all decks when it is nil."
  (interactive
   (list (when current-prefix-arg
           (or (emacs-anki--read-deck) ""))))
  (when (emacs-anki--side-window-live-p)
    (emacs-anki--close-side-window))
  (setq emacs-anki--timer-review nil)
  (let ((emacs-anki-deck (cond ((null deck) emacs-anki-deck)
                               ((and (stringp deck)
                                     (string-empty-p deck))
                                nil)
                               (t deck)))
        (buffer (get-buffer-create emacs-anki--buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'emacs-anki-review-mode)
        (emacs-anki-review-mode))
      (emacs-anki--show-loading))
    (pop-to-buffer buffer)
    (redisplay t)
    (with-current-buffer buffer
      (condition-case err
          (emacs-anki--start-session)
        (error (emacs-anki--show-error err))))))

(defun emacs-anki-refresh ()
  "Rebuild the review queue and restart counting."
  (interactive)
  (if (not (derived-mode-p 'emacs-anki-review-mode))
      (let ((buffer (emacs-anki--review-buffer)))
        (if buffer
            (with-current-buffer buffer
              (emacs-anki-refresh))
          (user-error "No Anki review is open")))
    (emacs-anki--show-loading)
    (redisplay t)
    (condition-case err
        (emacs-anki--start-session)
      (error (emacs-anki--show-error err)))))

(defun emacs-anki-show-answer ()
  "Reveal the answer to the current card."
  (interactive)
  (if (not (derived-mode-p 'emacs-anki-review-mode))
      (let ((buffer (emacs-anki--review-buffer)))
        (if buffer
            (with-current-buffer buffer
              (emacs-anki-show-answer))
          (user-error "No Anki review is open")))
    (unless emacs-anki--card
      (user-error "There is no current card"))
    (unless emacs-anki--answer-shown
      (setq emacs-anki--answer-shown t
            emacs-anki--last-error nil)
      (emacs-anki--render t)
      (message "1 Again, 2 Hard, 3 Good, 4 Easy"))))

(defun emacs-anki--submit (ease)
  "Submit EASE for the current card and advance.
EASE is 1 (Again), 2 (Hard), 3 (Good), or 4 (Easy)."
  (unless emacs-anki--card
    (user-error "There is no current card"))
  (when (and emacs-anki-require-answer-reveal
             (not emacs-anki--answer-shown))
    (user-error "Press SPC to show the answer first"))
  (let* ((card-id (alist-get 'cardId emacs-anki--card))
         (answers (vector `((cardId . ,card-id) (ease . ,ease))))
         (result (emacs-anki--request "answerCards"
                                       `((answers . ,answers)))))
    (unless (and (consp result) (eq (car result) t))
      (emacs-anki--fail
       "Anki refused the answer (the card may be suspended, buried, or open in Anki's reviewer)"))
    (unless (hash-table-p emacs-anki--answered-ids)
      (setq emacs-anki--answered-ids (make-hash-table :test #'eql)))
    (puthash card-id t emacs-anki--answered-ids)
    (setq emacs-anki--reviewed (1+ emacs-anki--reviewed)
          emacs-anki--card nil
          emacs-anki--answer-shown nil
          emacs-anki--last-error nil)
    (if (and emacs-anki--timer-review
             emacs-anki-close-after-timer-review
             (emacs-anki--side-window-live-p))
        (emacs-anki--close-side-window "Card reviewed.")
      (emacs-anki--advance))))

(defun emacs-anki--submit-suspend ()
  "Suspend the current card and advance."
  (unless emacs-anki--card
    (user-error "There is no current card"))
  (let* ((card-id (alist-get 'cardId emacs-anki--card))
         (result (emacs-anki--request "suspend"
                                      `((cards . ,(vector card-id))))))
    (unless (eq result t)
      (emacs-anki--fail
       "Anki could not suspend card %s (it may already be suspended)"
       card-id))
    (unless (hash-table-p emacs-anki--suspended-ids)
      (setq emacs-anki--suspended-ids (make-hash-table :test #'eql)))
    (puthash card-id t emacs-anki--suspended-ids)
    (setq emacs-anki--suspended (1+ (or emacs-anki--suspended 0))
          emacs-anki--card nil
          emacs-anki--answer-shown nil
          emacs-anki--last-error nil)
    (if (and emacs-anki--timer-review
             emacs-anki-close-after-timer-review
             (emacs-anki--side-window-live-p))
        (emacs-anki--close-side-window "Card suspended.")
      (emacs-anki--advance))))

(defun emacs-anki--answer (ease)
  "Answer the current card with EASE, reporting API errors politely."
  (if (not (derived-mode-p 'emacs-anki-review-mode))
      (let ((buffer (emacs-anki--review-buffer)))
        (if buffer
            (with-current-buffer buffer
              (emacs-anki--answer ease))
          (user-error "No Anki review is open")))
    (condition-case err
        (emacs-anki--submit ease)
      (error
       (let ((message (error-message-string err)))
         (setq emacs-anki--last-error message)
         (emacs-anki--render t)
         (message "Anki review: %s" message))))))

;;;###autoload
(defun emacs-anki-suspend ()
  "Suspend the current card and move to the next one."
  (interactive)
  (if (not (derived-mode-p 'emacs-anki-review-mode))
      (let ((buffer (emacs-anki--review-buffer)))
        (if buffer
            (with-current-buffer buffer
              (emacs-anki-suspend))
          (user-error "No Anki review is open")))
    (condition-case err
        (emacs-anki--submit-suspend)
      (error
       (let ((message (error-message-string err)))
         (setq emacs-anki--last-error message)
         (emacs-anki--render t)
         (message "Anki review: %s" message))))))

(defun emacs-anki-again ()
  "Rate the current card Again."
  (interactive)
  (emacs-anki--answer 1))

(defun emacs-anki-hard ()
  "Rate the current card Hard."
  (interactive)
  (emacs-anki--answer 2))

(defun emacs-anki-good ()
  "Rate the current card Good."
  (interactive)
  (emacs-anki--answer 3))

(defun emacs-anki-easy ()
  "Rate the current card Easy."
  (interactive)
  (emacs-anki--answer 4))

(defvar emacs-anki-review-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "SPC") #'emacs-anki-show-answer)
    (define-key map (kbd "RET") #'emacs-anki-show-answer)
    (define-key map (kbd "1") #'emacs-anki-again)
    (define-key map (kbd "2") #'emacs-anki-hard)
    (define-key map (kbd "3") #'emacs-anki-good)
    (define-key map (kbd "4") #'emacs-anki-easy)
    (define-key map (kbd "s") #'emacs-anki-suspend)
    (define-key map (kbd "g") #'emacs-anki-refresh)
    (define-key map (kbd "q") #'emacs-anki-dismiss)
    (define-key map (kbd "C-v") #'scroll-up-command)
    (define-key map (kbd "M-v") #'scroll-down-command)
    map)
  "Keymap for `emacs-anki-review-mode'.")

(define-derived-mode emacs-anki-review-mode special-mode "Anki-Review"
  "Major mode for reviewing Anki cards.

\\{emacs-anki-review-mode-map}"
  (setq-local truncate-lines nil)
  (setq-local word-wrap t)
  (setq-local cursor-type nil)
  (visual-line-mode 1)
  (setq buffer-read-only t))

(provide 'emacs-anki)
;;; emacs-anki.el ends here
