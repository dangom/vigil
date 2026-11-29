;;; vigil-without-cooked-tests.el --- vigil where cooked is not -*- lexical-binding: t; -*-

;; Run with nothing of cooked's on the load path: a fresh Emacs that has
;; never heard of it.  Every file loads, a session whose agent is in some
;; other terminal is shown with its calls, and a buffer of any kind can be
;; told which session it is of.
;;
;;   emacs -Q --batch -L emacs -l tests/vigil-without-cooked-tests.el \
;;         -f ert-run-tests-batch-and-exit
;;
;; With cooked on the load path these are skipped: they would say nothing.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)

(defconst vigil-without-cooked-tests--files
  (directory-files (expand-file-name "../emacs"
                                     (file-name-directory (or load-file-name buffer-file-name)))
                   nil "\\`vigil[^~]*\\.el\\'")
  "Every file of vigil's.")

(defvar vigil-without-cooked-tests--time 0)

(defun vigil-without-cooked-tests--write (session seconds report)
  "Write REPORT as SESSION's next report, SECONDS after the one before."
  (let* ((directory (expand-file-name session vigil-directory))
         (time (cl-incf vigil-without-cooked-tests--time seconds))
         (file (expand-file-name (format "%d-%05d-1.json" (floor time) (random 99999))
                                 directory)))
    (make-directory directory t)
    (with-temp-file file (insert (json-serialize report)))
    (set-file-times file (seconds-to-time time))
    file))

(defmacro vigil-without-cooked-tests--with-session (&rest body)
  "Run BODY with the session \"elsewhere.1\" reported: a prompt, a command
that printed, a file read, and a reply."
  (declare (indent 0))
  `(let ((vigil-directory (make-temp-file "vigil-without-cooked" t))
         (vigil-without-cooked-tests--time (- (float-time) 600))
         (call (lambda (event id tool input &rest more)
                 `((hook_event_name . ,event) (tool_name . ,tool) (tool_use_id . ,id)
                   (tool_input . ,input) (cwd . "/tmp") ,@more))))
     (vigil-survey-forget)
     (unwind-protect
         (progn
           (vigil-without-cooked-tests--write
            "elsewhere.1" 0 '((hook_event_name . "UserPromptSubmit") (prompt . "Run it")
                              (cwd . "/tmp")))
           (vigil-without-cooked-tests--write
            "elsewhere.1" 1 (funcall call "PreToolUse" "c1" "Bash" '((command . "make test"))))
           (vigil-without-cooked-tests--write
            "elsewhere.1" 3 (funcall call "PostToolUse" "c1" "Bash" '((command . "make test"))
                                     '(tool_response . ((stdout . "12 passed")))))
           (vigil-without-cooked-tests--write
            "elsewhere.1" 1 (funcall call "PostToolUse" "r1" "Read"
                                     '((file_path . "/tmp/a.py"))
                                     '(tool_response
                                       . ((file . ((content . "def f():\n    return 1\n")))))))
           (vigil-without-cooked-tests--write
            "elsewhere.1" 2 '((hook_event_name . "Stop")
                              (last_assistant_message . "It passes.")))
           ,@body)
       (dolist (buffer (buffer-list))
         (when (string-prefix-p "*vigil" (buffer-name buffer)) (kill-buffer buffer)))
       (delete-directory vigil-directory t)
       (vigil-survey-forget))))

(ert-deftest vigil-without-cooked-every-file-loads ()
  "Each file of vigil's loads in an Emacs that has nothing of cooked's, and
loads nothing of cooked's."
  (skip-unless (not (locate-library "cooked-popup")))
  (dolist (file vigil-without-cooked-tests--files)
    (ert-info (file)
      (should (require (intern (file-name-sans-extension file)) nil t))))
  (should-not (seq-filter (lambda (feature)
                            (string-prefix-p "cooked" (symbol-name feature)))
                          features))
  ;; Setting it up asks nothing of cooked either.
  (let ((vigil-directory (make-temp-file "vigil-without-cooked" t)))
    (unwind-protect (vigil-setup)
      (when vigil--directory-watch
        (ignore-errors (file-notify-rm-watch vigil--directory-watch))
        (setq vigil--directory-watch nil))
      (delete-directory vigil-directory t))))

(ert-deftest vigil-without-cooked-shows-a-session-run-elsewhere ()
  "A session whose agent is in no buffer of this Emacs: M-x vigil lists what it
did, a call of it opens in a window with what it printed, `q' closes it and
comes back, and its context is listed."
  (skip-unless (not (locate-library "cooked-popup")))
  (require 'vigil)
  (require 'vigil-status)
  (vigil-without-cooked-tests--with-session
    (cl-letf (((symbol-function 'vigil-ui-width) (lambda (&rest _) 120)))
      (let* ((vigil-status-detail nil)
             (status (save-window-excursion (vigil "elsewhere.1"))))
        (switch-to-buffer status)
        (should (string-match-p "not open in this Emacs" (format "%s" header-line-format)))
        (vigil-status-show-commands)
        (should (string-match-p "make test" (buffer-string)))
        (goto-char (point-min))
        (search-forward "make test")
        (should (equal (get-text-property (point) 'vigil-status-call) "c1"))
        ;; The call, in a window: there is no pop-up to show it in.
        (vigil-status-act)
        (should-not (eq (current-buffer) status))
        (should (string-match-p "make test" (buffer-string)))
        (should (string-match-p "12 passed" (buffer-string)))
        (should (vigil-show-showing-p (current-buffer)))
        ;; Its calls are kept in a buffer of its own, which is no agent's.
        (let ((kept (vigil--session-buffer "elsewhere.1")))
          (should kept)
          (should (buffer-local-value 'vigil-session-elsewhere kept))
          (should-not (vigil-base-session-buffer "elsewhere.1"))
          (should (= (hash-table-count (buffer-local-value 'vigil--calls kept)) 2)))
        ;; The next call is a file read, highlighted as a file is.
        (call-interactively (key-binding "]"))
        (should (string-match-p "/tmp/a.py" (buffer-string)))
        (goto-char (point-min))
        (search-forward "def")
        (should (eq (get-text-property (1- (point)) 'face) 'font-lock-keyword-face))
        ;; `q' closes it, and comes back to the list.
        (should (memq (key-binding "q") '(vigil-show--quit vigil-popup-quit)))
        (call-interactively (key-binding "q"))
        (should (eq (window-buffer) status))
        (should-not (vigil-show-showing-p (vigil--session-buffer "elsewhere.1")))
        ;; The context, entry by entry.
        (with-current-buffer status (vigil-status-context))
        (let ((context (cl-find-if (lambda (buffer)
                                     (eq (buffer-local-value 'major-mode buffer)
                                         'vigil-context-mode))
                                   (buffer-list))))
          (should context)
          (should (string-match-p "make test" (with-current-buffer context (buffer-string)))))
        ;; What acts on the conversation says there is none here.
        (with-current-buffer status
          (should-error (vigil-status-turn) :type 'user-error))))))

(ert-deftest vigil-without-cooked-a-buffer-is-told-its-session ()
  "A buffer of any kind that names a session keeps its calls, as a buffer of
cooked's does: another terminal's, in Emacs."
  (skip-unless (not (locate-library "cooked-popup")))
  (require 'vigil)
  (vigil-without-cooked-tests--with-session
    (with-temp-buffer
      ;; Of no session, it is refused.
      (should-error (vigil-mode 1) :type 'user-error)
      (setq vigil-session "elsewhere.1")
      (should (equal (vigil-base-session) "elsewhere.1"))
      (vigil-mode 1)
      (vigil--scan (current-buffer))
      (should (= (hash-table-count vigil--calls) 2))
      (should (eq (vigil-base-session-buffer "elsewhere.1") (current-buffer)))
      (should (eq (vigil-agent-buffer "elsewhere.1") (current-buffer)))
      (vigil-mode -1))
    (should-error (vigil-agent-buffer "nobody.1") :type 'user-error)))

(provide 'vigil-without-cooked-tests)
;;; vigil-without-cooked-tests.el ends here
