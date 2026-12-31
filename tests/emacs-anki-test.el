;;; emacs-anki-test.el --- Tests for emacs-anki -*- lexical-binding: t; -*-

;;; Commentary:

;; Run with:
;;   emacs --batch -L . -l tests/emacs-anki-test.el \
;;     -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'seq)
(require 'emacs-anki)

(defun emacs-anki-test--card (id)
  "Return a fake AnkiConnect card record with ID."
  `((cardId . ,id)
    (question . ,(format "<div class=\"card\">Question %d</div>" id))
    (answer . ,(format "<div class=\"card\">Answer %d</div>" id))
    (deckName . "Test Deck")
    (nextReviews . ("1m" "10m" "1d" "4d"))))

(ert-deftest emacs-anki-test-search-query-with-deck ()
  "A deck name is quoted and combined with the configured query."
  (let ((emacs-anki-deck "My Deck")
        (emacs-anki-query "is:due"))
    (should (equal (emacs-anki--search-query)
                   "deck:\"My Deck\" (is:due)"))))

(ert-deftest emacs-anki-test-search-query-without-deck ()
  "Without a deck, only the configured query is used."
  (let ((emacs-anki-deck nil)
        (emacs-anki-query "(is:due OR is:new)"))
    (should (equal (emacs-anki--search-query)
                   "(is:due OR is:new)"))))

(ert-deftest emacs-anki-test-search-query-escapes-quotes ()
  "Quotes and backslashes in deck names are escaped."
  (let ((emacs-anki-deck "Say \"hi\"\\now")
        (emacs-anki-query "is:due"))
    (should (equal (emacs-anki--search-query)
                   "deck:\"Say \\\"hi\\\"\\\\now\" (is:due)"))))

(ert-deftest emacs-anki-test-empty-query-is-an-error ()
  "An empty search should be reported rather than matching everything."
  (let ((emacs-anki-query "  "))
    (should-error (emacs-anki--search-query)
                  :type 'error)))

(ert-deftest emacs-anki-test-html-rendering-keeps-inline-text ()
  "Basic inline formatting is rendered without spurious line breaks."
  (let* ((rendered (emacs-anki--render-html
                    "<p><b>Hello</b> &amp; <i>world</i></p>"))
         (plain (substring-no-properties (string-trim rendered))))
    (should (equal plain "Hello & world"))))

(ert-deftest emacs-anki-test-initial-state-shows-question-only ()
  "Starting a session displays the front and hides the answer."
  (cl-letf (((symbol-function 'emacs-anki--find-cards)
             (lambda () '(42 43)))
            ((symbol-function 'emacs-anki--media-directory)
             (lambda () "/tmp/"))
            ((symbol-function 'emacs-anki--request)
             (lambda (action &optional params)
               (should (equal action "cardsInfo"))
               (let* ((cards (alist-get 'cards params))
                      (id (aref cards 0)))
                 (list (emacs-anki-test--card id))))))
    (with-temp-buffer
      (emacs-anki-review-mode)
      (emacs-anki--start-session)
      (should (= emacs-anki--reviewed 0))
      (should (= emacs-anki--total 2))
      (should (equal (alist-get 'cardId emacs-anki--card) 42))
      (should (equal emacs-anki--queue '(43)))
      (should (string-match-p "Question 42" (buffer-string)))
      (should-not (string-match-p "Answer 42" (buffer-string)))
      (should (string-match-p "SPC show answer" (buffer-string)))
      (should-not (string-match-p "\\[1\\] Again" (buffer-string))))))

(ert-deftest emacs-anki-test-show-answer-reveals-buttons ()
  "SPC reveals the answer and the four rating buttons."
  (cl-letf (((symbol-function 'emacs-anki--find-cards)
             (lambda () '(42)))
            ((symbol-function 'emacs-anki--media-directory)
             (lambda () "/tmp/"))
            ((symbol-function 'emacs-anki--request)
             (lambda (_action &optional _params)
               (list (emacs-anki-test--card 42)))))
    (with-temp-buffer
      (emacs-anki-review-mode)
      (emacs-anki--start-session)
      (should-not emacs-anki--answer-shown)
      (emacs-anki-show-answer)
      (should emacs-anki--answer-shown)
      (should (string-match-p "Answer 42" (buffer-string)))
      (should (string-match-p "\\[1\\] Again (1m)" (buffer-string)))
      (should (string-match-p "\\[3\\] Good (1d)" (buffer-string))))))

(ert-deftest emacs-anki-test-good-submits-ease-three-and-advances ()
  "Pressing 3 sends ease 3 to Anki and shows the next card."
  (let ((requests nil))
    (cl-letf (((symbol-function 'emacs-anki--find-cards)
               (lambda () '(42 43)))
              ((symbol-function 'emacs-anki--media-directory)
               (lambda () "/tmp/"))
              ((symbol-function 'emacs-anki--request)
               (lambda (action &optional params)
                 (push (list action params) requests)
                 (pcase action
                   ("cardsInfo"
                    (let* ((cards (alist-get 'cards params))
                           (id (aref cards 0)))
                      (list (emacs-anki-test--card id))))
                   ("answerCards" '(t))
                   (_ (error "Unexpected request: %s" action))))))
      (with-temp-buffer
        (emacs-anki-review-mode)
        (emacs-anki--start-session)
        (emacs-anki-show-answer)
        (emacs-anki-good)
        (should (= emacs-anki--reviewed 1))
        (should (equal (alist-get 'cardId emacs-anki--card) 43))
        (should (equal emacs-anki--queue nil))
        (should (string-match-p "Question 43" (buffer-string)))
        (let* ((call (seq-find (lambda (item) (equal (car item) "answerCards"))
                               requests))
               (params (nth 1 call))
               (answers (alist-get 'answers params)))
          (should call)
          (should (equal (aref answers 0)
                         '((cardId . 42) (ease . 3)))))))))

(ert-deftest emacs-anki-test-rejected-answer-keeps-current-card ()
  "A false response from answerCards does not advance the queue."
  (cl-letf (((symbol-function 'emacs-anki--request)
             (lambda (_action &optional _params) '(:json-false))))
    (with-temp-buffer
      (emacs-anki-review-mode)
      (setq emacs-anki--card (emacs-anki-test--card 42)
            emacs-anki--answer-shown t)
      (should-error (emacs-anki--submit 3)
                    :type 'error)
      (should (= emacs-anki--reviewed 0))
      (should (equal (alist-get 'cardId emacs-anki--card) 42)))))

(ert-deftest emacs-anki-test-empty-queue-shows-completion ()
  "An empty search result produces a helpful message."
  (cl-letf (((symbol-function 'emacs-anki--find-cards)
             (lambda () nil))
            ((symbol-function 'emacs-anki--media-directory)
             (lambda () nil)))
    (with-temp-buffer
      (emacs-anki-review-mode)
      (emacs-anki--start-session)
      (should (= emacs-anki--total 0))
      (should (string-match-p "No cards match" (buffer-string)))
      (should (string-match-p "is:due" (buffer-string))))))

(ert-deftest emacs-anki-test-key-bindings ()
  "The number keys map to the expected rating commands."
  (should (eq (lookup-key emacs-anki-review-mode-map (kbd "1"))
              #'emacs-anki-again))
  (should (eq (lookup-key emacs-anki-review-mode-map (kbd "2"))
              #'emacs-anki-hard))
  (should (eq (lookup-key emacs-anki-review-mode-map (kbd "3"))
              #'emacs-anki-good))
  (should (eq (lookup-key emacs-anki-review-mode-map (kbd "4"))
              #'emacs-anki-easy))
  (should (eq (lookup-key emacs-anki-review-mode-map (kbd "SPC"))
              #'emacs-anki-show-answer)))


(ert-deftest emacs-anki-test-side-window-action ()
  "The side-window action uses the configured side and width."
  (let ((emacs-anki-side-window-side 'right)
        (emacs-anki-side-window-width 60))
    (let ((action (emacs-anki--side-window-action)))
      (should (equal (alist-get 'side action) 'right))
      (should (equal (alist-get 'window-width action) 60))
      (should (equal (alist-get 'preserve-size action) '(t . nil)))
      (should (equal (alist-get 'slot action) 0)))))

(ert-deftest emacs-anki-test-side-window-action-left ()
  "The left side uses the same width-based action as the right side."
  (let ((emacs-anki-side-window-side 'left)
        (emacs-anki-side-window-width 55))
    (let ((action (emacs-anki--side-window-action)))
      (should (equal (alist-get 'side action) 'left))
      (should (equal (alist-get 'window-width action) 55))
      (should (equal (alist-get 'preserve-size action) '(t . nil))))))

(ert-deftest emacs-anki-test-side-window-action-top-and-bottom ()
  "Top and bottom popups use a fitted height instead of a width."
  (dolist (side '(top bottom))
    (let ((emacs-anki-side-window-side side)
          (emacs-anki-side-window-height 12))
      (let ((action (emacs-anki--side-window-action)))
        (should (equal (alist-get 'side action) side))
        (should (equal (alist-get 'window-height action) 12))
        (should (equal (alist-get 'preserve-size action) '(nil . t)))
        (should-not (assq 'window-width action))))))

(ert-deftest emacs-anki-test-side-window-action-falls-back-to-right ()
  "An invalid side is treated as the default right side."
  (let ((emacs-anki-side-window-side 'diagonal))
    (should (eq (alist-get 'side (emacs-anki--side-window-action)) 'right))))

(ert-deftest emacs-anki-test-old-side-option-alias ()
  "The old `emacs-anki-side' name controls the review popup side."
  (let ((emacs-anki-side 'bottom))
    (should (eq emacs-anki-side-window-side 'bottom))
    (should (eq (alist-get 'side (emacs-anki--side-window-action)) 'bottom))))

(ert-deftest emacs-anki-test-timer-mode-starts-and-stops ()
  "Enabling the timer mode starts the timer, disabling stops it."
  (let ((started 0)
        (stopped 0))
    (cl-letf (((symbol-function 'emacs-anki--start-timer)
               (lambda () (cl-incf started)))
              ((symbol-function 'emacs-anki--stop-timer)
               (lambda () (cl-incf stopped))))
      (unwind-protect
          (progn
            (emacs-anki-timer-mode 1)
            (should emacs-anki-timer-mode)
            (should (= started 1)))
        (emacs-anki-timer-mode -1)))
    (should (= stopped 1))))

(ert-deftest emacs-anki-test-timer-skips-when-review-visible ()
  "The timer does not open a second review while one is visible."
  (let ((opened nil))
    (cl-letf (((symbol-function 'emacs-anki--review-visible-p)
               (lambda () t))
              ((symbol-function 'emacs-anki-popup)
               (lambda (&optional _timer) (setq opened t))))
      (emacs-anki--on-timer)
      (should-not opened))))

(ert-deftest emacs-anki-test-timer-opens-popup ()
  "The timer asks the public popup entry point for a timer review."
  (let ((opened nil))
    (cl-letf (((symbol-function 'emacs-anki--review-visible-p)
               (lambda () nil))
              ((symbol-function 'emacs-anki-popup)
               (lambda (&optional timer) (setq opened timer))))
      (emacs-anki--on-timer)
      (should (eq opened t)))))

(ert-deftest emacs-anki-test-popup-focuses-visible-review ()
  "Opening a popup while a review is visible just focuses it."
  (let ((focused nil)
        (displayed nil))
    (cl-letf (((symbol-function 'emacs-anki--review-visible-p)
               (lambda () t))
              ((symbol-function 'emacs-anki--focus-review-window)
               (lambda () (setq focused t)))
              ((symbol-function 'emacs-anki--display-side-window)
               (lambda (&optional _timer) (setq displayed t))))
      (emacs-anki-popup nil)
      (should focused)
      (should-not displayed))))

(ert-deftest emacs-anki-test-popup-displays-timer-review ()
  "The public popup entry point passes the timer flag through."
  (let ((displayed 'unset))
    (cl-letf (((symbol-function 'emacs-anki--review-visible-p)
               (lambda () nil))
              ((symbol-function 'emacs-anki--display-side-window)
               (lambda (&optional timer) (setq displayed timer))))
      (emacs-anki-popup t)
      (should (eq displayed t)))))

(ert-deftest emacs-anki-test-timer-answer-closes-after-one-card ()
  "A timer review closes after one answer by default."
  (let ((closed nil)
        (advanced nil))
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (_action &optional _params) '(t)))
              ((symbol-function 'emacs-anki--side-window-live-p)
               (lambda () t))
              ((symbol-function 'emacs-anki--close-side-window)
               (lambda (&optional message) (setq closed message)))
              ((symbol-function 'emacs-anki--advance)
               (lambda () (setq advanced t))))
      (with-temp-buffer
        (emacs-anki-review-mode)
        (setq emacs-anki--card (emacs-anki-test--card 42)
              emacs-anki--answer-shown t
              emacs-anki--timer-review t)
        (emacs-anki--submit 3)
        (should (= emacs-anki--reviewed 1))
        (should (equal closed "Card reviewed."))
        (should-not advanced)))))

(ert-deftest emacs-anki-test-timer-answer-can-continue ()
  "With closing disabled, a timer review advances to the next card."
  (let ((closed nil)
        (advanced nil)
        (emacs-anki-close-after-timer-review nil))
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (_action &optional _params) '(t)))
              ((symbol-function 'emacs-anki--side-window-live-p)
               (lambda () t))
              ((symbol-function 'emacs-anki--close-side-window)
               (lambda (&optional message) (setq closed message)))
              ((symbol-function 'emacs-anki--advance)
               (lambda () (setq advanced t))))
      (with-temp-buffer
        (emacs-anki-review-mode)
        (setq emacs-anki--card (emacs-anki-test--card 42)
              emacs-anki--answer-shown t
              emacs-anki--timer-review t)
        (emacs-anki--submit 3)
        (should (= emacs-anki--reviewed 1))
        (should-not closed)
        (should advanced)))))

(ert-deftest emacs-anki-test-timer-empty-queue-closes ()
  "A timer review with no due cards closes instead of showing a blank side window."
  (let ((closed nil))
    (cl-letf (((symbol-function 'emacs-anki--find-cards)
               (lambda () nil))
              ((symbol-function 'emacs-anki--media-directory)
               (lambda () nil))
              ((symbol-function 'emacs-anki--side-window-live-p)
               (lambda () t))
              ((symbol-function 'emacs-anki--close-side-window)
               (lambda (&optional message) (setq closed message))))
      (with-temp-buffer
        (emacs-anki-review-mode)
        (setq emacs-anki--timer-review t)
        (emacs-anki--start-session)
        (should (equal closed "No cards due."))
        (should (= emacs-anki--reviewed 0))))))

(ert-deftest emacs-anki-test-compatibility-aliases ()
  "Legacy alt names continue to point at the canonical implementation."
  (should (eq (indirect-function 'emacs-anki-mode)
              (indirect-function 'emacs-anki-timer-mode)))
  (should (eq (indirect-function 'emacs-anki-review-now)
              (indirect-function 'emacs-anki-now)))
  (let ((emacs-anki-interval 9))
    (should (= emacs-anki-timer-interval 9))))


(ert-deftest emacs-anki-test-emacs-anki-shim ()
  "The package provides its canonical feature and review mode."
  (require 'emacs-anki)
  (should (featurep 'emacs-anki))
  (should (eq (indirect-variable 'emacs-anki-mode)
              (indirect-variable 'emacs-anki-timer-mode)))
  (should (fboundp 'emacs-anki-review-mode)))


(ert-deftest emacs-anki-test-blind-rating-submits ()
  "A rating can be submitted from the question side by default."
  (let ((advanced nil))
    (cl-letf (((symbol-function 'emacs-anki--request)
               (lambda (_action &optional _params) '(t)))
              ((symbol-function 'emacs-anki--advance)
               (lambda () (setq advanced t))))
      (with-temp-buffer
        (emacs-anki-review-mode)
        (setq emacs-anki--card (emacs-anki-test--card 42)
              emacs-anki--answer-shown nil)
        (let ((emacs-anki-require-answer-reveal nil))
          (emacs-anki--submit 3))
        (should (= emacs-anki--reviewed 1))
        (should advanced)))))

(ert-deftest emacs-anki-test-rating-can-require-reveal ()
  "With the guard enabled, rating before reveal is rejected."
  (cl-letf (((symbol-function 'emacs-anki--request)
             (lambda (_action &optional _params) '(t))))
    (with-temp-buffer
      (emacs-anki-review-mode)
      (setq emacs-anki--card (emacs-anki-test--card 42)
            emacs-anki--answer-shown nil)
      (let ((emacs-anki-require-answer-reveal t))
        (should-error (emacs-anki--submit 3) :type 'user-error))
      (should (= emacs-anki--reviewed 0)))))

(ert-deftest emacs-anki-test-blind-rating-hint ()
  "The question side advertises blind rating only when it is allowed."
  (cl-letf (((symbol-function 'emacs-anki--find-cards)
             (lambda () '(42)))
            ((symbol-function 'emacs-anki--media-directory)
             (lambda () nil))
            ((symbol-function 'emacs-anki--request)
             (lambda (_action &optional _params)
               (list (emacs-anki-test--card 42)))))
    (with-temp-buffer
      (emacs-anki-review-mode)
      (let ((emacs-anki-require-answer-reveal nil))
        (emacs-anki--start-session)
        (should (string-match-p "rate blind" (buffer-string))))
      (let ((emacs-anki-require-answer-reveal t))
        (emacs-anki--render)
        (should-not (string-match-p "rate blind" (buffer-string)))))))

(ert-deftest emacs-anki-test-render-refits-side-window ()
  "Rendering refreshes a tracked top/bottom side window height."
  (let ((refit nil))
    (cl-letf (((symbol-function 'emacs-anki--refit-review-side-window)
               (lambda () (setq refit t))))
      (with-temp-buffer
        (emacs-anki-review-mode)
        (emacs-anki--render)
        (should refit)))))

(ert-deftest emacs-anki-test-refit-review-side-window ()
  "Refit runs only when the tracked side window shows the current buffer."
  (let ((fitted nil)
        (window-buffer-value nil))
    (with-temp-buffer
      (setq window-buffer-value (current-buffer))
      (cl-letf (((symbol-function 'window-live-p)
                 (lambda (window) (eq window 'fake-window)))
                ((symbol-function 'window-buffer)
                 (lambda (window)
                   (and (eq window 'fake-window) window-buffer-value)))
                ((symbol-function 'emacs-anki--fit-side-window)
                 (lambda (window) (setq fitted window))))
        (setq emacs-anki--side-window 'fake-window)
        (emacs-anki--refit-review-side-window))
      (should (eq fitted 'fake-window)))
    (setq fitted nil)
    (with-temp-buffer
      (cl-letf (((symbol-function 'window-live-p)
                 (lambda (window) (eq window 'fake-window)))
                ((symbol-function 'window-buffer)
                 (lambda (window)
                   (and (eq window 'fake-window) window-buffer-value)))
                ((symbol-function 'emacs-anki--fit-side-window)
                 (lambda (window) (setq fitted window))))
        (setq emacs-anki--side-window 'fake-window)
        (emacs-anki--refit-review-side-window))
      (should-not fitted))))

(ert-deftest emacs-anki-test-display-side-window-fits-after-session ()
  "A side-window popup is fitted after the first card is rendered."
  (let ((events nil)
        (buffer-name (format " *anki-test-%s*" (random))))
    (unwind-protect
        (let ((emacs-anki-focus-on-popup nil)
              (emacs-anki--side-window nil)
              (emacs-anki--buffer-name buffer-name))
          (cl-letf (((symbol-function 'display-buffer)
                     (lambda (&rest _args)
                       (push 'display events)
                       'fake-window))
                    ((symbol-function 'window-live-p)
                     (lambda (window) (eq window 'fake-window)))
                    ((symbol-function 'emacs-anki--start-session)
                     (lambda () (push 'session events)))
                    ((symbol-function 'emacs-anki--fit-side-window)
                     (lambda (_window) (push 'fit events))))
            (emacs-anki--display-side-window)))
      (let ((buffer (get-buffer buffer-name)))
        (when (buffer-live-p buffer)
          (kill-buffer buffer))))
    (should (equal events '(fit session display)))))

(provide 'emacs-anki-test)
;;; emacs-anki-test.el ends here
