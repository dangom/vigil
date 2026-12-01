;;; vigil-status-tests.el --- A session, and its views -*- lexical-binding: t; -*-

;; Reports written the way `vigil hook' writes them, in a directory of the
;; test's own, of a session at work in the repository of
;; vigil-codebase-fixture.el.
;;
;;   emacs -Q --batch -L emacs -l tests/vigil-status-tests.el \
;;         -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'vigil-status)
(require 'vigil-codebase-fixture
         (expand-file-name "vigil-codebase-fixture.el"
                           (file-name-directory (or load-file-name buffer-file-name))))

(defvar vigil-directory)

(defconst vigil-status-tests--program
  (expand-file-name "../bin/vigil"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "The vigil of this checkout.")
(defvar vigil-status-tests--time 0)

(defun vigil-status-tests--write (session seconds report)
  "Write REPORT as SESSION's next report, SECONDS after the one before."
  (let* ((directory (expand-file-name session vigil-directory))
         (time (cl-incf vigil-status-tests--time seconds))
         (file (expand-file-name (format "%d-%05d-1.json" (floor time)
                                         (random 99999))
                                 directory)))
    (make-directory directory t)
    (with-temp-file file (insert (json-serialize report)))
    (set-file-times file (seconds-to-time time))
    file))

(defun vigil-status-tests--call (event tool id input &rest more)
  "A report of the call ID to TOOL with INPUT: EVENT, and MORE of it."
  `((hook_event_name . ,event) (tool_name . ,tool) (tool_use_id . ,id)
    (tool_input . ,input) ,@more))

(defmacro vigil-status-tests--with-session (&rest body)
  "Run BODY with the session \"proj.1\" reported, at work in the fixture's `root'.
Ten minutes ago, a prompt: a command of 3 seconds, one that reported no end,
and a reply.  Then a prompt: an edit, and a command still going."
  (declare (indent 0))
  `(vigil-codebase-tests--with-repository
     (let ((vigil-directory (make-temp-file "vigil-status" t))
           (vigil-status-tests--time (- (float-time) 600))
           (write (lambda (seconds report)
                    (vigil-status-tests--write "proj.1" seconds
                                               (append report `((cwd . ,root)))))))
       (vigil-survey-forget)
       (unwind-protect
           (progn
             (funcall write 0 '((hook_event_name . "UserPromptSubmit")
                                (prompt . "Make the tests pass\nall of them")))
             (funcall write 1 (vigil-status-tests--call
                               "PreToolUse" "Bash" "c1"
                               '((command . "make test") (description . "Run the tests"))))
             (funcall write 3 (vigil-status-tests--call
                               "PostToolUse" "Bash" "c1"
                               '((command . "make test") (description . "Run the tests"))
                               '(tool_response . ((stdout . "ok")))))
             (funcall write 1 (vigil-status-tests--call
                               "PreToolUse" "Bash" "c2" '((command . "./lint"))))
             (funcall write 5 '((hook_event_name . "Stop")
                                (last_assistant_message . "They pass.\n\nAll twelve.")))
             (funcall write 60 '((hook_event_name . "UserPromptSubmit")
                                 (prompt . "Now the docs")))
             (funcall write 2 (vigil-status-tests--call
                               "PostToolUse" "Edit" "e1" `((file_path . ,(concat root "c.txt")))
                               '(tool_response . ((ok . t)))))
             (funcall write 1 (vigil-status-tests--call
                               "PreToolUse" "Bash" "c3" '((command . "./serve"))))
             ,@body)
         (delete-directory vigil-directory t)
         (vigil-survey-forget)))))

(defmacro vigil-status-tests--in-buffer (&rest body)
  "Run BODY in the buffer `M-x vigil' shows for \"proj.1\"."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'vigil-ui-width) (lambda (&rest _) 120)))
     (let* ((vigil-status-detail (bound-and-true-p vigil-status-tests--detail))
            (buffer (save-window-excursion (vigil "proj.1"))))
       (unwind-protect (with-current-buffer buffer ,@body)
         (kill-buffer buffer)))))

(defvar vigil-status-tests--detail nil
  "Whether the buffers the tests open show what is at point beside the list.")

(ert-deftest vigil-status-reads-the-turns ()
  "A session's turns: prompt, calls and reply, and which calls are still going."
  (vigil-status-tests--with-session
    (let* ((turns (vigil-status-turns "proj.1"))
           (first (car turns))
           (second (cadr turns))
           (call (lambda (turn id)
                   (cl-find id (plist-get turn :calls)
                            :key #'vigil-survey-step-id :test #'equal))))
      (should (= (length turns) 2))
      (should (equal (vigil-survey-step-text (plist-get first :reply))
                     "They pass.\n\nAll twelve."))
      (should-not (plist-get second :reply))
      (should (= (round (- (plist-get first :end) (plist-get first :start))) 10))
      ;; c1 took its three seconds; c2 never said it ended, and its agent
      ;; went on: it is not running, and nobody knows how long it took.
      (should (= (round (vigil-status--took (funcall call first "c1"))) 3))
      (should-not (vigil-status--running-p (funcall call first "c2")))
      (should-not (vigil-status--took (funcall call first "c2")))
      ;; c3 is the last thing heard of: it is going.
      (should (vigil-status--running-p (funcall call second "c3")))
      (should (equal (vigil-status--counts (plist-get first :calls))
                     "2 calls: 2 commands; 1 reported no end"))
      (should (equal (vigil-status--counts (plist-get second :calls))
                     "2 calls: 1 command, 1 edit")))))

(ert-deftest vigil-status-says-durations-shortly ()
  (should (equal (mapcar #'vigil-status--duration '(0.44 12 185 3725 nil))
                 '("0.4s" "12s" "3m05s" "1h02m" ""))))

(ert-deftest vigil-status-finds-the-commits-and-the-changelog ()
  "The commits since a time, oldest first, with the versions each added."
  (skip-unless (executable-find "git"))
  (vigil-codebase-tests--with-repository
    (vigil-codebase-tests--write root "CHANGELOG.md"
                                 "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] - 2026-01-01\n")
    (vigil-codebase-tests--git root "add" "CHANGELOG.md")
    (vigil-codebase-tests--git root "commit" "-q" "-m" "Keep a changelog")
    (vigil-codebase-tests--git root "tag" "v0.2.0")
    (let ((commits (vigil-status-commits root (- (float-time) 600))))
      ;; The fixture's, and this one last.
      (should (> (length commits) 1))
      (let ((last (car (last commits))))
        (should (equal (plist-get last :subject) "Keep a changelog"))
        (should (equal (plist-get last :versions) '("Unreleased" "0.2.0")))
        (should (string-match-p "tag: v0.2.0" (plist-get last :refs))))
      (should-not (plist-get (car commits) :versions))
      ;; None of them is from before the time asked of.
      (should-not (vigil-status-commits root (+ (float-time) 600))))))

(ert-deftest vigil-status-shows-the-session-in-short ()
  "The status view: what it is, how much it did, and the commits since."
  (skip-unless (executable-find "git"))
  (vigil-status-tests--with-session
    (vigil-status-tests--in-buffer
      (let ((text (buffer-string)))
        (should (equal vigil-status--root root))
        ;; What it is of is in the header line, and its views in the tab line.
        (should (string-match-p "proj\\.1 .*not open in this Emacs" header-line-format))
        (should (string-match-p "s Status .*P Prompts .*a Answers .*c Commands .*l Changes .*b Build"
                                tab-line-format))
        (should (string-match-p "^Prompts +2, the last at" text))
        (should (string-match-p "^Calls +4: 3 commands, 1 edit; 1 reported no end$" text))
        (should (string-match-p "^Running +1 call: ./serve$" text))
        (should (string-match-p "No snapshot is kept of it" text))
        (should (string-match-p "^ +2 +.*Now the docs" text))
        (should (string-match-p "^Commits since it began" text))
        ;; No line ends in spaces, and none is wider than it was laid out in.
        (should-not (string-match-p " $" text))
        (should (<= (apply #'max (mapcar #'string-width (split-string text "\n"))) 120))))))

(ert-deftest vigil-status-shows-prompts-answers-commands-and-the-build ()
  "Each view of the buffer, and what the keys at point do."
  (skip-unless (executable-find "git"))
  (vigil-status-tests--with-session
    (vigil-status-tests--in-buffer
      ;; Prompts: each with what it led to, all but the last folded.
      (vigil-status-show-prompts)
      (let ((text (buffer-string)))
        (should (eq vigil-status--view 'prompts))
        (should (string-match-p "^ +1 +.*Make the tests pass all of them +2 (1 failed)$" text))
        ;; The prompt as it was written: its indentation is not in the text.
        (should (string-match-p "^Make the tests pass\nall of them$" text))
        (should (string-match-p "^ +\\+1\\.0s +3\\.0s +command +Run the tests$" text))
        (should (string-match-p "command +no end +\\./lint$" text))
        (should (string-match-p "^They pass\\.\n\nAll twelve\\.$" text))
        (should (string-match-p "command +running +./serve$" text))
        (should (string-match-p "No reply yet" text)))
      ;; The last prompt first, and showing; the one before it folded.
      (goto-char (point-min))
      (vigil-status-next-heading)
      (should (looking-at-p " +2 "))
      (should-not (vigil-ui-folded-p (vigil-ui-fold-here)))
      (vigil-status-next-heading)
      (should (looking-at-p " +1 "))
      (should (vigil-ui-folded-p (vigil-ui-fold-here)))
      ;; Folded or not is said at the line's beginning.
      (should (equal (overlay-get (overlay-get (vigil-ui-fold-here)
                                               'vigil-ui-fold-marker)
                                  'display)
                     "▸"))
      (vigil-status-act)
      (should-not (vigil-ui-folded-p (vigil-ui-fold-here)))
      (vigil-status-copy)
      (should (equal (current-kill 0) "Make the tests pass\nall of them"))
      ;; Drawn again, it is as it was left: both open.
      (vigil-status--render)
      (goto-char (point-min))
      (vigil-status-next-heading)
      (should-not (vigil-ui-folded-p (vigil-ui-fold-here)))
      (vigil-status-next-heading)
      (should (looking-at-p " +1 "))
      (should-not (vigil-ui-folded-p (vigil-ui-fold-here)))
      ;; Answers: the replies alone, and the one at point copied whole.
      (vigil-status-show-answers)
      (let ((text (buffer-string)))
        (should (string-match-p "^ +1 +[0-9:]+ +Make the tests pass all of them\nThey pass\\." text))
        (should-not (string-match-p "Run the tests" text))
        (should (string-match-p "1 prompt has no reply yet" text)))
      (goto-char (point-min))
      (vigil-status-next-heading)
      (forward-line 1)
      (vigil-status-copy)
      (should (equal (current-kill 0) "They pass.\n\nAll twelve."))
      ;; Commands: as they ran, then the longest first.
      (vigil-status-show-commands)
      (let ((text (buffer-string)))
        (should (string-match-p "^Commands +3, .* in all$" text))
        (should (string-match-p "^No end +1 ended" text))
        (should (string-match-p "\\./serve\n.* \\./lint\n.*Run the tests" text)))
      (vigil-status-by-duration)
      (should (string-match-p "./serve\n.*Run the tests\n.* \\./lint" (buffer-string)))
      ;; Build: the prompts and the commits made since, the last first.
      (vigil-status-show-build)
      (let ((text (buffer-string)))
        (should (string-match-p
                 "◆ .*\n +[0-9:]+ +2 +Now the docs\n +[0-9:]+ +1 +Make the tests pass all of them"
                 text)))
      (goto-char (point-min))
      (search-forward "◆")
      (should (stringp (get-text-property (point) 'vigil-status-commit)))
      ;; What acts on the agent's conversation says that there is none here.
      (should (string-match-p "not open in this Emacs"
                              (cadr (should-error (vigil-status-turn)
                                                  :type 'user-error))))
      ;; What only reads its reports needs none: they are read into a
      ;; buffer that is no agent's.
      (unwind-protect
          (let ((context (save-window-excursion (vigil-status-context))))
            (should (eq (buffer-local-value 'major-mode context) 'vigil-context-mode))
            (should (equal (buffer-name context) "*context: proj.1*"))
            (should (string-match-p "make test" (with-current-buffer context
                                                  (buffer-string))))
            (should (buffer-local-value 'vigil-session-elsewhere
                                        (vigil--session-buffer "proj.1")))
            (should-not (vigil-status--agent "proj.1"))
            (kill-buffer context))
        (when-let* ((kept (get-buffer "*vigil agent: proj.1*"))) (kill-buffer kept))))))

(ert-deftest vigil-status-shows-what-is-changing-now ()
  "The changes view: the files that differ since the last prompt, the last
written first and its diff showing; read again, it goes to what changed."
  (skip-unless (executable-find "git"))
  (vigil-status-tests--with-session
    (let ((vigil-snapshot-program vigil-status-tests--program)
          (process-environment
           (append '("VIGIL_SESSION=proj.1" "GIT_CONFIG_GLOBAL=/dev/null"
                     "GIT_CONFIG_SYSTEM=/dev/null")
                   process-environment)))
      ;; A snapshot as the hook keeps one when a prompt is given.
      (with-temp-buffer
        (insert (json-serialize `((hook_event_name . "UserPromptSubmit") (session_id . "s1")
                                  (prompt_id . "p1") (cwd . ,root))))
        (should (eq 0 (call-process-region (point-min) (point-max)
                                           vigil-status-tests--program t t nil "snapshot"))))
      (vigil-codebase-tests--write root "a.py" "def f():\n    z = 1\n    return z\n\n\ndef g():\n    return 3\n")
      (set-file-times (expand-file-name "a.py" root) (time-subtract nil 60))
      (vigil-codebase-tests--write root "made.txt" "one\ntwo\n")
      (vigil-status-tests--in-buffer
        (vigil-status-show-changes)
        (let ((text (buffer-string)))
          (should (string-match-p "^Counted +since the last prompt" text))
          (should (string-match-p "^Changed +1 new, 1 changed +\\+3 −1$" text))
          ;; The last written first, in the list and under it.
          (should (string-match-p "^  \\+ made\\.txt +\\+2 .*\n  ~ a\\.py +\\+1 −1" text))
          (should (string-match-p "^    \\+one\n    \\+two$" text))
          (should (string-match-p "^    -    return 2\n    \\+    return 3$" text)))
        ;; made.txt's diff shows, and a.py's waits to be opened.
        (vigil-status--goto-file "made.txt")
        (should-not (vigil-ui-folded-p (vigil-ui-fold-here)))
        (goto-char (point-min))
        (search-forward "+    return 3")
        (should (invisible-p (point)))
        ;; A line of a diff is that line of its file.
        (should (equal (get-text-property (point) 'vigil-status-file) "a.py"))
        (should (= (get-text-property (point) 'vigil-status-line) 7))
        ;; Written again, and read again: it goes to the line that is new.
        (vigil-codebase-tests--write root "made.txt" "one\ntwo\nthree\n")
        (vigil-status--auto)
        (should (looking-at-p "    \\+three"))
        ;; Counted from the session's beginning, where it is the same here.
        (vigil-status-toggle-since)
        (should (string-match-p "^Counted +since the session began" (buffer-string)))))))

(ert-deftest vigil-status-gives-each-prompt-what-changed-after-it ()
  "A message sent while the agent works is kept under its turn's id, and has
its own snapshot: what changed after it is its own, not the turn's first
prompt's."
  (skip-unless (executable-find "git"))
  (vigil-codebase-tests--with-repository
    (let ((vigil-snapshot-program vigil-status-tests--program)
          (process-environment
           (append '("VIGIL_SESSION=proj.1" "GIT_CONFIG_GLOBAL=/dev/null"
                     "GIT_CONFIG_SYSTEM=/dev/null")
                   process-environment))
          (hook (lambda (event)
                  (with-temp-buffer
                    (insert (json-serialize `((hook_event_name . ,event) (session_id . "s1")
                                              (prompt_id . "p1") (cwd . ,root))))
                    (should (eq 0 (call-process-region
                                   (point-min) (point-max)
                                   vigil-status-tests--program t t nil "snapshot")))))))
      (funcall hook "UserPromptSubmit")
      (vigil-codebase-tests--write root "first.txt" "after the prompt\n")
      ;; The same turn, the same id: a message sent meanwhile.
      (funcall hook "UserPromptSubmit")
      (vigil-codebase-tests--write root "second.txt" "after the message\nand more\n")
      (funcall hook "Stop")
      (let* ((span (vigil-status--span root "proj.1"))
             (built (vigil-status--read-built root span))
             (files (lambda (entry)
                      (mapcar (lambda (change) (plist-get change :file)) (nth 2 entry)))))
        ;; One a turn for the review; one a prompt here.
        (should (= (length (plist-get span :prompts)) 1))
        (should (= (length (plist-get built :prompts)) 2))
        (should (equal (funcall files (car (plist-get built :prompts))) '("first.txt")))
        (should (equal (funcall files (cadr (plist-get built :prompts))) '("second.txt")))
        (should (= (length (plist-get built :changes)) 2))))))

(ert-deftest vigil-status-steps-among-its-prompts-changes ()
  "What changed after a prompt is shown as one of the session's prompts: the
others are a key away, and so is the prompt, back in the session's buffer."
  (skip-unless (executable-find "git"))
  (vigil-status-tests--with-session
    (vigil-status-tests--in-buffer
      (let* ((vigil-snapshot-use-magit nil)
             (commit (lambda (back)
                       (string-trim (vigil-git root "rev-parse"
                                               (format "HEAD~%d" back)))))
             (starts (mapcar (lambda (turn) (plist-get turn :start)) vigil-status--turns))
             shown)
        ;; As the snapshots would say: a.py and c.txt after the first
        ;; prompt, a.py after the second.
        (setq vigil-status--built
              (list :prompts
                    (list (list (nth 0 starts) "p1" nil (funcall commit 2) (funcall commit 1))
                          (list (nth 1 starts) "p2" nil (funcall commit 1) (funcall commit 0)))))
        (let ((steps (vigil-status--steps)))
          (should (equal (mapcar (lambda (step) (plist-get step :turn)) steps) '(1 2)))
          (should (equal (plist-get (car steps) :text) "Make the tests pass\nall of them"))
          (should (equal (plist-get (car steps) :to-time) (nth 1 starts))))
        (vigil-status-show-prompts)
        (goto-char (text-property-any (point-min) (point-max) 'vigil-status-turn 1))
        (unwind-protect
            (progn
              (setq shown (save-window-excursion (vigil-status-diff)))
              (with-current-buffer shown
                (should (string-match-p
                         "\\`1/2  Changed after prompt 1 of proj\\.1, until the next"
                         (buffer-string)))
                (should (string-match-p "^\\+notes$" (buffer-string)))
                (vigil-snapshot-next)
                (should (string-match-p
                         "\\`2/2  Changed after prompt 2 of proj\\.1, until the next"
                         (buffer-string)))
                (should (string-match-p "^\\+    z = 1$" (buffer-string)))
                ;; Back to the prompt.
                (save-window-excursion
                  (vigil-snapshot-visit-prompt)
                  (should (eq (current-buffer) buffer))
                  (should (eq vigil-status--view 'prompts))
                  (should (eql (get-text-property (point) 'vigil-status-turn) 2)))))
          (when (buffer-live-p shown) (kill-buffer shown)))
        ;; And from anywhere, by when it was given.
        (save-window-excursion
          (vigil-status-goto-prompt "proj.1" (+ (nth 0 starts) 1))
          (should (eq (current-buffer) buffer))
          (should (eql (get-text-property (point) 'vigil-status-turn) 1)))
        (should-error (vigil-status-goto-prompt "proj.1" 5) :type 'user-error)
        (should-error (vigil-status-goto-prompt "no-such" 5) :type 'user-error)
        (should (eq (lookup-key vigil-status-mode-map (kbd "B")) #'vigil-status-log))))))

(ert-deftest vigil-status-follows-a-subagent ()
  "A subagent's thread: what it was asked, did, wrote and reported.  What it
hands back comes as a prompt and begins no turn; and a file it edits while
a command of its agent's runs is its own, not the command's."
  (vigil-status-tests--with-session
    (let ((sub '((agent_id . "sub1") (agent_type . "Explore"))))
      (funcall write 60 '((hook_event_name . "UserPromptSubmit") (prompt . "Look into it")))
      (funcall write 1 (vigil-status-tests--call
                        "PreToolUse" "Agent" "a1"
                        '((description . "Look into the docs") (subagent_type . "Explore")
                          (prompt . "Read the docs.\nSay what is missing."))))
      (funcall write 0 (vigil-status-tests--call
                        "PostToolUse" "Agent" "a1"
                        '((description . "Look into the docs") (subagent_type . "Explore")
                          (prompt . "Read the docs.\nSay what is missing."))
                        '(tool_response . ((status . "async_launched") (agentId . "sub1")))))
      (funcall write 0 `((hook_event_name . "SubagentStart") ,@sub))
      ;; The agent looks while its subagent edits.
      (funcall write 1 (vigil-status-tests--call
                        "PreToolUse" "Bash" "g1" '((command . "grep -n docs c.txt"))))
      (funcall write 1 (apply #'vigil-status-tests--call
                              "PostToolUse" "Edit" "e9" `((file_path . ,(concat root "d.txt")))
                              '(tool_response . ((ok . t))) sub))
      (funcall write 1 (vigil-status-tests--call
                        "PostToolUse" "Bash" "g1" '((command . "grep -n docs c.txt"))
                        '(tool_response . ((stdout . "")))))
      (funcall write 1 (apply #'vigil-status-tests--call
                              "PostToolUse" "SubagentHandback" "h1"
                              '((message . "Found it.\nIn d.txt.")) sub))
      (funcall write 0 `((hook_event_name . "SubagentStop") ,@sub))
      (funcall write 1 '((hook_event_name . "Stop") (last_assistant_message . "Waiting.")))
      (funcall write 1 '((hook_event_name . "UserPromptSubmit")
                         (prompt . "<agent-message from=\"sub1\">\nFound it.\n</agent-message>")))
      (funcall write 2 '((hook_event_name . "Stop") (last_assistant_message . "Done.")))
      ;; The agent's own summary of a long conversation ends as a subagent does.
      (funcall write 1 '((hook_event_name . "SubagentStop") (agent_id . "ghost")
                         (agent_type . "") (last_assistant_message . "<analysis>"))))
    (let ((vigil-status-tests--detail nil))
      (vigil-status-tests--in-buffer
        ;; One turn, from the prompt to the reply after what was handed back.
        (should (= (length vigil-status--turns) 3))
        (let ((turn (car (last vigil-status--turns))))
          (should (equal (vigil-survey-step-text (plist-get turn :prompt)) "Look into it"))
          (should (equal (vigil-survey-step-text (plist-get turn :reply)) "Done.")))
        (should (= (length vigil-status--subagents) 1))
        (let ((subagent (car vigil-status--subagents)))
          (should (equal (plist-get subagent :type) "Explore"))
          (should (eq (plist-get subagent :status) 'done))
          (should (= (plist-get subagent :turn) 3))
          (should (= (length (plist-get subagent :calls)) 2))
          (should (equal (plist-get subagent :report) "Found it.\nIn d.txt."))
          (should (equal (vigil-status--subagent-files subagent) '("d.txt")))
          ;; The call that launched it lasted as long as it did.
          (should (>= (vigil-status--lasted (plist-get subagent :launch)) 3)))
        ;; A snapshot says the files differed after the look: the subagent's doing.
        (let ((look (cl-find "g1" (plist-get (car (last vigil-status--turns)) :calls)
                             :key #'vigil-survey-step-id :test #'equal))
              (alone (cl-find "c1" (plist-get (car vigil-status--turns) :calls)
                              :key #'vigil-survey-step-id :test #'equal)))
          (puthash "g1" '(:commit "x") vigil-status--wrote)
          (puthash "c1" '(:commit "x") vigil-status--wrote)
          (should-not (vigil-status--wrote-p look))
          (should (vigil-status--wrote-p alone)))
        (vigil-status-show-subagents)
        (let ((text (buffer-string)))
          (should (string-match-p "^Subagents +1, 0 running" text))
          (should (string-match-p "Explore.*Look into the docs" text))
          (should (string-match-p "Say what is missing\\." text))
          (should (string-match-p "In d\\.txt\\." text)))
        (goto-char (text-property-any (point-min) (point-max) 'vigil-status-heading t))
        (should (equal (vigil-status--thing) '(subagent . "sub1")))
        (with-current-buffer (vigil-status--detail-draw (vigil-status--thing))
          (should (string-match-p "Reported" (buffer-string)))
          (should (string-match-p "Found it\\." (buffer-string))))
        ;; In the list of commands, a subagent's are marked as its own.
        (vigil-status-show-status)
        (should (string-match-p "^Subagents +1, 0 running" (buffer-string)))))))

(defun vigil-status-tests--write-team (write root)
  "With WRITE, report a third prompt of \"proj.1\" that launches two subagents.
\"sub1\", an Explore not waited for, edits d.txt of ROOT, hands back and is
done; \"sub2\", a general-purpose one, runs a command and is still at it."
  (let ((sub1 '((agent_id . "sub1") (agent_type . "Explore")))
        (sub2 '((agent_id . "sub2") (agent_type . "general-purpose")))
        (launch (lambda (event id description type prompt &rest more)
                  (apply #'vigil-status-tests--call event "Agent" id
                         `((description . ,description) (subagent_type . ,type)
                           (prompt . ,prompt))
                         more))))
    (funcall write 60 '((hook_event_name . "UserPromptSubmit") (prompt . "Look into it")))
    (funcall write 1 (funcall launch "PreToolUse" "a1" "Look into the docs" "Explore"
                              "Read the docs.\nSay what is missing."))
    (funcall write 0 (funcall launch "PostToolUse" "a1" "Look into the docs" "Explore"
                              "Read the docs.\nSay what is missing."
                              '(tool_response . ((status . "async_launched")
                                                 (agentId . "sub1")))))
    (funcall write 0 `((hook_event_name . "SubagentStart") ,@sub1))
    (funcall write 1 (funcall launch "PreToolUse" "a2" "Time the build" "general-purpose"
                              "Build it.\nSay how long it took."))
    (funcall write 0 (funcall launch "PostToolUse" "a2" "Time the build" "general-purpose"
                              "Build it.\nSay how long it took."
                              '(tool_response . ((status . "async_launched")
                                                 (agentId . "sub2")))))
    (funcall write 0 `((hook_event_name . "SubagentStart") ,@sub2))
    (funcall write 1 (apply #'vigil-status-tests--call
                            "PostToolUse" "Edit" "e9" `((file_path . ,(concat root "d.txt")))
                            '(tool_response . ((ok . t))) sub1))
    (funcall write 1 (apply #'vigil-status-tests--call
                            "PostToolUse" "Bash" "b1"
                            '((command . "make docs") (description . "Build the docs"))
                            '(tool_response . ((stdout . "a.md"))) sub1))
    (funcall write 1 (apply #'vigil-status-tests--call
                            "PostToolUse" "SubagentHandback" "h1"
                            '((message . "## Report\n\nFound it.\nIn d.txt.")) sub1))
    (funcall write 0 `((hook_event_name . "SubagentStop") ,@sub1))
    (funcall write 1 '((hook_event_name . "Stop") (last_assistant_message . "Waiting.")))
    (funcall write 1 (apply #'vigil-status-tests--call
                            "PreToolUse" "Bash" "m1"
                            '((command . "make") (description . "Build everything")) sub2))))

(ert-deftest vigil-status-shows-a-subagent-alone ()
  "A subagent as a session is shown: what it was asked is its prompt, the
calls it made are its calls, what it reported is its reply; and every view
is of it.  `i' goes into the one at point, and `^' comes back up."
  (vigil-status-tests--with-session
    (vigil-status-tests--write-team write root)
    (let ((vigil-status-detail nil) session)
      (cl-letf (((symbol-function 'vigil-ui-width) (lambda (&rest _) 120)))
        (unwind-protect
            (save-window-excursion
              (setq session (vigil "proj.1"))
              (with-current-buffer session
                (vigil-status-show-subagents)
                (should-error (vigil-status-up) :type 'user-error)
                (should (vigil-status--goto-subagent "sub1"))
                (vigil-status-into))
              (set-buffer (window-buffer))
              (should (equal (buffer-name) "*vigil: proj.1 ↳ sub1*"))
              (should (equal vigil-status--of "sub1"))
              ;; One turn: asked, did, reported.
              (should (= (length vigil-status--turns) 1))
              (let ((turn (car vigil-status--turns)))
                (should (equal (vigil-survey-step-text (plist-get turn :prompt))
                               "Read the docs.\nSay what is missing."))
                (should (equal (mapcar #'vigil-survey-step-id (plist-get turn :calls))
                               '("e9" "b1" "h1")))
                (should (equal (vigil-survey-step-text (plist-get turn :reply))
                               "## Report\n\nFound it.\nIn d.txt."))
                ;; Its timeline is of its own calls: not blank.
                (should (string-match-p "[█▓░▒]" (vigil-status--timeline turn 10))))
              (let ((text (buffer-string)))
                (should (string-match-p "^Subagent +Explore of proj\\.1, launched under its prompt 3"
                                        text))
                (should (string-match-p "^Asked +Look into the docs" text))
                (should (string-match-p "^Stands +done" text))
                (should (string-match-p "^Calls +3: " text)))
              ;; Its commands are its own: nobody else's, and by nobody else.
              (vigil-status-show-commands)
              (should (string-match-p "Build the docs" (buffer-string)))
              (should-not (string-match-p "make test\\|Build everything\\|↳" (buffer-string)))
              (vigil-status-show-answers)
              (should (string-match-p "Found it\\." (buffer-string)))
              (vigil-status-show-subagents)
              (should (string-match-p "launched none of its own" (buffer-string)))
              ;; Its conversation is not one to fork.
              (should-error (vigil-status-fork 'after nil) :type 'user-error)
              ;; One still at work has no reply, and is said to be at work.
              (with-current-buffer (vigil "proj.1" "sub2")
                (should-not (plist-get (car vigil-status--turns) :reply))
                (should (string-match-p "^Stands +at work" (buffer-string)))
                (should (string-match-p "^Running +1 call: Build everything" (buffer-string)))
                (kill-buffer))
              ;; And back up: the session, at its line.
              (vigil-status-up)
              (set-buffer (window-buffer))
              (should (eq (current-buffer) session))
              (should (eq vigil-status--view 'subagents))
              (should (equal (get-text-property (point) 'vigil-status-subagent) "sub1"))
              ;; The session itself is as it was: three turns, every call.
              (should-not vigil-status--of)
              (should (= (length vigil-status--turns) 3)))
          (dolist (name '("*vigil: proj.1*" "*vigil: proj.1 ↳ sub1*"))
            (when (get-buffer name) (kill-buffer name))))))))

(ert-deftest vigil-status-counts-a-subagents-changes-from-when-it-began ()
  "Of a session's snapshots, a subagent's are those kept while it worked:
from the last kept before it began, to the last kept before it was done."
  (let* ((at (lambda (time) (list :time time :commit (format "c%d" time))))
         (order (mapcar at '(0 10 20 30 40)))
         (span (list :host "s" :from (car order) :to (car (last order)) :order order))
         (done (vigil-status--subagent-span
                span (list :start 12 :end 28 :status 'done :calls nil)))
         (going (vigil-status--subagent-span
                 span (list :start 12 :status 'running :calls nil)))
         (early (vigil-status--subagent-span
                 span (list :start 41 :end 42 :status 'done :calls nil))))
    (should (equal (plist-get (plist-get done :from) :commit) "c10"))
    ;; A few seconds after it was done still count: a snapshot takes a moment.
    (should (equal (plist-get (plist-get done :to) :commit) "c30"))
    (should (equal (mapcar (lambda (snapshot) (plist-get snapshot :commit))
                           (plist-get done :order))
                   '("c20" "c30")))
    ;; At work: to the session's last.
    (should (equal (plist-get (plist-get going :to) :commit) "c40"))
    ;; None kept since it began: nothing differs.
    (should (eq (plist-get early :from) (plist-get early :to)))
    (should-not (vigil-status--subagent-span nil (list :start 1)))))

(ert-deftest vigil-team-shows-the-agents-at-work-together ()
  "A session's own agent and its subagents, a line each under the prompt
that launched them: how each stands and what it is doing.  The one at point
is shown beside, and RET goes into it."
  (require 'vigil-team)
  (vigil-status-tests--with-session
    (vigil-status-tests--write-team write root)
    (let ((vigil-team-detail nil) (vigil-status-detail nil) team)
      (cl-letf (((symbol-function 'vigil-ui-width) (lambda (&rest _) 140)))
        (unwind-protect
            (save-window-excursion
              (setq team (vigil-team "proj.1"))
              (with-current-buffer team
                ;; The prompt that launched them, and no other: it is the last.
                (should (equal (mapcar (lambda (group) (plist-get (car group) :index))
                                       (vigil-team--groups))
                               '(3)))
                (let ((text (buffer-string)))
                  (should (string-match-p "^Prompt 3 .*Look into it" text))
                  (should-not (string-match-p "^Prompt [12] " text))
                  (should (string-match-p "● done +the agent" text))
                  ;; Done: the first line of what it reported that says something.
                  (should (string-match-p
                           "● done +↳ Explore .*Look into the docs +Found it\\." text))
                  ;; At work: the call it has going.
                  (should (string-match-p
                           "▶ at work +↳ general-purpose .*Time the build +Bash Build everything"
                           text)))
                (should (string-match-p "1 at work" header-line-format))
                (should (string-match-p "2 subagents, 1 done" header-line-format))
                ;; Each on the one line of time, from the prompt to now.
                (let ((lane (lambda (id)
                              (let ((subagent (vigil-status--subagent id))
                                    (group (car (vigil-team--groups))))
                                (vigil-team--lane
                                 (plist-get subagent :start)
                                 (+ (plist-get subagent :start)
                                    (vigil-status--subagent-took subagent))
                                 (plist-get subagent :calls)
                                 (vigil-team--span group) 40)))))
                  (should (= (string-width (funcall lane "sub1")) 40))
                  ;; One that is done stops; one at work goes on to now.
                  (should (string-match-p " \\'" (funcall lane "sub1")))
                  (should (string-match-p "[^ ]\\'" (funcall lane "sub2"))))
                ;; Beside: where the agent at point is.
                (goto-char (vigil-team--line-of '(3 . "sub2")))
                (with-current-buffer (vigil-team--detail-draw '(3 . "sub2"))
                  (let ((text (buffer-string)))
                    (should (string-match-p "Build it\\.\nSay how long it took\\." text))
                    (should (string-match-p "^Going now: 1 call" text))
                    (should (string-match-p "^No report yet" text)))
                  (goto-char (point-min))
                  (should (text-property-search-forward 'vigil-status-call "m1" #'equal)))
                (with-current-buffer (vigil-team--detail-draw '(3 . "sub1"))
                  (let ((text (buffer-string)))
                    (should (string-match-p "^Reported\n" text))
                    (should (string-match-p "^Its 3 calls, the last first" text))
                    (should (string-match-p "^Wrote 1 file\n  d\\.txt" text))))
                (with-current-buffer (vigil-team--detail-draw '(3))
                  (should (string-match-p "^Replied\n *Waiting\\." (buffer-string))))
                ;; Into the one at point: `M-x vigil', of it alone.
                (vigil-team-open))
              (set-buffer (window-buffer))
              (should (equal (buffer-name) "*vigil: proj.1 ↳ sub2*"))
              (should (equal vigil-status--of "sub2"))
              ;; The session's own agent: the session, at that prompt.
              (with-current-buffer team
                (goto-char (vigil-team--line-of '(3)))
                (vigil-team-open))
              (set-buffer (window-buffer))
              (should (equal (buffer-name) "*vigil: proj.1*"))
              (should (eq vigil-status--view 'prompts))
              (should (eql (get-text-property (point) 'vigil-status-turn) 3)))
          (dolist (name '("*vigil: proj.1*" "*vigil: proj.1 ↳ sub2*"
                          "*vigil team: proj.1*" "*vigil team detail: proj.1*"))
            (when (get-buffer name) (kill-buffer name))))))))

(ert-deftest vigil-team-shows-an-agent-that-works-alone ()
  "A session that launched no subagent: its own agent, under its last prompt."
  (require 'vigil-team)
  (vigil-status-tests--with-session
    (let ((vigil-team-detail nil) team)
      (cl-letf (((symbol-function 'vigil-ui-width) (lambda (&rest _) 100)))
        (unwind-protect
            (save-window-excursion
              (setq team (vigil-team "proj.1"))
              (with-current-buffer team
                (should (string-match-p "^Prompt 2 .*Now the docs" (buffer-string)))
                (should (string-match-p "▶ at work +the agent .*Bash ./serve" (buffer-string)))
                (should (string-match-p "launched no subagent" (buffer-string)))
                (should (equal (get-text-property (point) 'vigil-team-agent) '(2)))))
          (when (get-buffer "*vigil team: proj.1*") (kill-buffer "*vigil team: proj.1*")))))))

(ert-deftest vigil-agents-lists-every-session-and-how-it-stands ()
  "Every session on a line: those at work first, and what each is doing."
  (require 'vigil-agents)
  (vigil-status-tests--with-session
    ;; One that answered, and one prompted long ago with nothing going.
    (vigil-status-tests--write "other.1" 1 '((hook_event_name . "UserPromptSubmit")
                                             (prompt . "Tidy the notes")))
    (vigil-status-tests--write "other.1" 1 '((hook_event_name . "Stop")
                                             (last_assistant_message . "Tidied.\nAll of them.")))
    (let ((vigil-status-tests--time (- (float-time) 4000)))
      (set-file-times
       (file-name-directory
        (vigil-status-tests--write "gone.1" 0 '((hook_event_name . "UserPromptSubmit")
                                                (prompt . "Wait for me"))))
       (seconds-to-time (- (float-time) 4000))))
    (clrhash vigil-agents--known)
    (let* ((vigil-agents-quiet 600)
           (summaries (vigil-agents-list))
           (states (mapcar (lambda (summary)
                             (cons (plist-get summary :session)
                                   (vigil-agents--state summary)))
                           summaries)))
      (should (equal states '(("proj.1" . working) ("gone.1" . quiet) ("other.1" . done))))
      (let ((working (car summaries)))
        (should (equal (plist-get working :prompt) "Now the docs"))
        (should (= (plist-get working :turn) 2))
        (should (= (length (plist-get working :going)) 1)))
      (should (equal (plist-get (car (last summaries)) :reply) "Tidied.\nAll of them."))
      ;; Not heard of for longer than is listed: left out, unless asked for.
      (let ((vigil-agents-recent 0.5))
        (should-not (assoc "gone.1" (mapcar (lambda (summary)
                                              (list (plist-get summary :session)))
                                            (vigil-agents-list))))
        (should (= (length (vigil-agents-list t)) 3))))
    ;; A fork says what it is of; and of two sessions that are one
    ;; conversation, the one last heard of is the one listed.
    (let ((process-environment (cons (concat "XDG_DATA_HOME=" vigil-directory)
                                     process-environment)))
      (vigil-status-tests--write "proj.1.fork-p2" 1 '((hook_event_name . "UserPromptSubmit")
                                                      (prompt . "A fork's note")
                                                      (session_id . "f1")))
      (vigil-status-tests--write "host.2" 1 '((hook_event_name . "UserPromptSubmit")
                                              (prompt . "Go on another way")
                                              (session_id . "f1")))
      (vigil-fork--note "f1" '(:host "proj.1" :turn 2 :where after) '(:kind fork))
      (clrhash vigil-agents--known)
      (let ((names (mapcar (lambda (summary) (plist-get summary :session))
                           (vigil-agents-list))))
        (should (member "host.2" names))
        (should-not (member "proj.1.fork-p2" names)))
      (should (equal (plist-get (vigil-agents-summary "host.2") :origin)
                     "fork of proj.1 #2"))
      (delete-directory (expand-file-name "host.2" vigil-directory) t)
      (delete-directory (expand-file-name "proj.1.fork-p2" vigil-directory) t)
      (clrhash vigil-agents--known))
    (cl-letf (((symbol-function 'vigil-agents--width) (lambda (&rest _) 160)))
      (let ((buffer (save-window-excursion (vigil-agents) (current-buffer))))
        (unwind-protect
            (with-current-buffer buffer
              (let ((text (buffer-string)))
                (should (string-match-p "▶ +proj\\.1 .*Now the docs.*\\./serve" text))
                (should (string-match-p "◌ +gone\\.1" text))
                (should (string-match-p "● +other\\.1 .*Tidy the notes +Tidied\\." text)))
              (goto-char (vigil-agents--line-of "other.1"))
              (should (equal (vigil-agents--session) "other.1")))
          (kill-buffer buffer))))))

(ert-deftest vigil-agents-shows-every-agent-at-work-on-one-line-of-time ()
  "Under a session, its subagents that worked lately; all on one line of time.
The agent at point is shown beside, and RET goes into it."
  (require 'vigil-agents)
  (vigil-status-tests--with-session
    (vigil-status-tests--write-team write root)
    (vigil-status-tests--write "other.1" 1 '((hook_event_name . "UserPromptSubmit")
                                             (prompt . "Tidy the notes")))
    (vigil-status-tests--write "other.1" 1 '((hook_event_name . "Stop")
                                             (last_assistant_message . "Tidied.")))
    (clrhash vigil-agents--known)
    (let ((vigil-agents-detail nil) (vigil-status-detail nil)
          (vigil-agents-span 60) (vigil-agents-spans '(15 60)))
      (cl-letf (((symbol-function 'vigil-agents--width) (lambda (&rest _) 160)))
        (unwind-protect
            (save-window-excursion
              (with-current-buffer (vigil-agents)
                (let ((text (buffer-string)))
                  (should (string-match-p "Last 1h" text))
                  ;; A session, and under it its subagents.
                  (should (string-match-p
                           (concat "proj\\.1 .*\n.*● +↳ Explore .*Look into the docs +Found it\\."
                                   "\n.*▶ +↳ general-purpose .*Time the build +Bash Build everything")
                           text))
                  (should (string-match-p "● +other\\.1 .*Tidy the notes +Tidied\\." text))
                  ;; No line is wider than the window.
                  (should (<= (apply #'max (mapcar #'string-width (split-string text "\n")))
                              160)))
                ;; Each on the line of time: the last hour, up to now.
                (let* ((summary (vigil-agents-summary "proj.1"))
                       (window (vigil-agents--window))
                       (lane (vigil-agents--lane (vigil-agents--stretches summary)
                                                 window 60))
                       (sub2 (cl-find "sub2" (plist-get summary :team)
                                      :key (lambda (subagent) (plist-get subagent :id))
                                      :test #'equal))
                       (from (plist-get sub2 :start))
                       (lane2 (vigil-agents--lane
                               (list (list from (+ from (vigil-status--subagent-took sub2))
                                           (plist-get sub2 :calls)))
                               window 60)))
                  (should (= (string-width lane) 60))
                  ;; Ten minutes of an hour: blank before it began.
                  (should (string-match-p "\\` \\{45,\\}[^ ]" lane))
                  ;; A subagent at work goes on to now.
                  (should (string-match-p "\\` \\{50,\\}[^ ]+\\'" lane2))
                  ;; One that was done before the time drawn is not listed.
                  (should (= (length (vigil-agents--team summary window)) 2))
                  (should (= (length (vigil-agents--team
                                      summary (cons (- (float-time) 1) (float-time))))
                             1)))
                (vigil-agents-cycle-span)
                (should (string-match-p "Last 15m" (buffer-string)))
                ;; Beside: the agent at point, and which session it is of.
                (goto-char (vigil-agents--line-of "proj.1" "sub1"))
                (should (equal (vigil-agents--session) "proj.1"))
                (with-current-buffer (vigil-agents--detail-draw
                                      (vigil-agents-summary "proj.1") "sub1")
                  (should (string-match-p "proj\\.1 .*↳ Explore" header-line-format))
                  (should (string-match-p "^Asked\n *Read the docs\\." (buffer-string)))
                  (should (string-match-p "Found it\\." (buffer-string))))
                (with-current-buffer (vigil-agents--detail-draw
                                      (vigil-agents-summary "other.1") nil)
                  (should (string-match-p "other\\.1 .*The agent" header-line-format))
                  (should (string-match-p "^Asked\n *Tidy the notes" (buffer-string))))
                ;; RET on a subagent: that subagent alone.
                (vigil-agents-open)
                (set-buffer (window-buffer))
                (should (equal vigil-status--of "sub1"))
                (should (equal vigil-status--session "proj.1"))))
          (dolist (name (list "*vigil agents*" vigil-agents--detail-name
                              "*vigil: proj.1*" "*vigil: proj.1 ↳ sub1*"))
            (when (get-buffer name) (kill-buffer name)))
          (clrhash vigil-agents--known))))))

(ert-deftest vigil-status-draws-a-turn-as-a-timeline ()
  "A turn's timeline: what its agent was doing in each share of it."
  (vigil-status-tests--with-session
    (let* ((turns (vigil-status-turns "proj.1"))
           (first (car turns))
           (strip (vigil-status--timeline first 10)))
      ;; Ten seconds, a character each: a second of nothing, three of a
      ;; command, a command that failed in the fifth, then nothing.
      ;; `make test' runs tests: it is drawn as a test.
      (should (equal (substring-no-properties strip) "─▞▞▞─█────"))
      (should (eq (get-text-property 1 'face strip) 'vigil-ui-kind-test))
      (should (eq (get-text-property 5 'face strip) 'vigil-ui-bad))
      (should (eq (get-text-property 0 'face strip) 'vigil-ui-dim))
      ;; In a list a turn is as long as it was, among the turns, and never
      ;; nothing.
      (let ((vigil-status--turns turns)
            (vigil-status-timeline-width 20))
        (should (= (length (vigil-status--timeline-in-list first)) 20))
        (should (= (length (vigil-status--timeline-in-list (cadr turns))) 6)))
      ;; An edit takes no time, and is drawn where it was made; a command
      ;; after which the files differed is drawn as an edit is.
      (should (equal (substring-no-properties (vigil-status--timeline (cadr turns) 3))
                     "──▓"))
      (let ((vigil-status--wrote (make-hash-table :test #'equal)))
        (puthash "c1" t vigil-status--wrote)
        (should (equal (substring-no-properties (vigil-status--timeline first 10))
                       "─▓▓▓─█────"))
        (should (equal (vigil-status--counts (plist-get first :calls))
                       "2 calls: 1 command, 1 write; 1 reported no end"))))))

(ert-deftest vigil-status-shows-what-is-at-point-beside-the-list ()
  "With the detail, the views are lists, and what is at point is drawn in
full in the buffer beside."
  (skip-unless (executable-find "git"))
  (vigil-status-tests--with-session
    (let ((vigil-status-tests--detail t))
      (vigil-status-tests--in-buffer
        (vigil-status-show-prompts)
        (let ((text (buffer-string)))
          ;; A line a prompt, with its timeline; nothing under it.
          (should (string-match-p "^ +1 +[0-9:]+ +10s +─+▞+[─█▞]* +Make the tests pass all of them" text))
          (should-not (string-match-p "They pass" text))
          (should (string-match-p "█ command .* ─ between calls" text)))
        ;; It lands on the last prompt, and that is what is beside.
        (should (equal (vigil-status--thing) '(turn . 2)))
        (vigil-status-next-heading)
        (should (equal (vigil-status--thing) '(turn . 1)))
        (with-current-buffer (vigil-status--detail-draw (vigil-status--thing))
          (let ((text (buffer-string)))
            (should (string-match-p "Prompt 1 .*10s .*2 calls: 2 commands; 1 reported no end"
                                    header-line-format))
            (should (string-match-p "^Prompt\nMake the tests pass\nall of them$" text))
            (should (string-match-p "\\+1\\.0s +3\\.0s +command +Run the tests$" text))
            (should (string-match-p "^Reply\nThey pass\\.\n\nAll twelve\\.$" text)))
          ;; A call there is opened as one in the list is: here, with no
          ;; agent's buffer, from the session's reports.
          (goto-char (point-min))
          (search-forward "Run the tests")
          (should (equal (get-text-property (point) 'vigil-status-call) "c1"))
          (unwind-protect
              (save-window-excursion
                (let ((shown (vigil-status-act)))
                  (should (string-match-p "make test" (with-current-buffer shown
                                                        (buffer-string))))
                  (vigil-show-quit)))
            (when-let* ((kept (get-buffer "*vigil agent: proj.1*"))) (kill-buffer kept))))
        ;; In the answers, the answer alone.
        (vigil-status-show-answers)
        (should-not (string-match-p "They pass" (buffer-string)))
        (should (equal (vigil-status--thing) '(answer . 1)))
        (with-current-buffer (vigil-status--detail-draw (vigil-status--thing))
          (should (string-match-p "They pass\\.\n\nAll twelve\\." (buffer-string)))
          (should-not (string-match-p "Run the tests" (buffer-string))))
        ;; A command, and a commit.
        (vigil-status-show-commands)
        (should (eq (car (vigil-status--thing)) 'call))
        (with-current-buffer (vigil-status--detail-draw '(call . "c1"))
          (should (string-match-p "^Run the tests$" (buffer-string)))
          (should (string-match-p "^Took +3\\.0s$" (buffer-string))))
        (vigil-status-show-build)
        (goto-char (point-min))
        (search-forward "◆")
        (should (eq (car (vigil-status--thing)) 'commit))
        (with-current-buffer (vigil-status--detail-draw (vigil-status--thing))
          (should (string-match-p "Commit [0-9a-f]\\{7\\}" header-line-format))
          (should (string-match-p "^Changed\n  .*|" (buffer-string))))
        ;; Without it, what a prompt led to is under its line again.
        (vigil-status-toggle-detail)
        (vigil-status-show-prompts)
        (should (string-match-p "They pass" (buffer-string)))))))

(ert-deftest vigil-status-shows-what-the-context-is-made-of ()
  "The context view: of what sectors the context is, each with the files it
read and the things of it; what each prompt added to it and where it was
summarized; the biggest things in it; and, beside the list, what the sector
or the prompt at point is made of.  A command in it leads to the commands."
  (let* ((vigil-directory (make-temp-file "vigil-status" t))
         (began (- (float-time) 600))
         (vigil-status-tests--time began)
         (transcript (expand-file-name "s.jsonl" vigil-directory))
         (said (lambda (prompt content &rest more)
                 `((type . "user") (promptId . ,prompt)
                   (message . ((role . "user") (content . ,content))) ,@more)))
         (model (lambda (id context written thought &rest blocks)
                  `((type . "assistant")
                    (message . ((id . ,id) (content . ,(vconcat blocks))
                                (usage . ((input_tokens . ,context)
                                          (output_tokens . ,written)
                                          (output_tokens_details
                                           . ((thinking_tokens . ,thought))))))))))
         (prompt (lambda (seconds text id)
                   (vigil-status-tests--write
                    "proj.1" seconds
                    `((hook_event_name . "UserPromptSubmit") (prompt . ,text)
                      (prompt_id . ,id) (transcript_path . ,transcript))))))
    (vigil-survey-forget)
    (clrhash vigil-tokens--ledgers)
    (unwind-protect
        (progn
          (funcall prompt 0 "Fix it" "p1")
          (vigil-status-tests--write
           "proj.1" 5 (vigil-status-tests--call "PostToolUse" "Bash" "t1"
                                                '((command . "make test"))
                                                '(tool_response . ((stdout . "ok")))))
          (funcall prompt 60 "Now the docs" "p2")
          (vigil-status-tests--write
           "proj.1" 5 (vigil-status-tests--call "PostToolUse" "Bash" "t3"
                                                '((command . "cat /src/proj/README.md"))
                                                '(tool_response . ((stdout . "r")))))
          (with-temp-file transcript
            (dolist (entry
                     (list
                      (funcall said "p1" "Fix it")
                      ;; 10000 read, 2 of them the prompt: the rest the system's.
                      (funcall model "m1" 10000 300 100 '((type . "thinking") (thinking . ""))
                               '((type . "tool_use") (id . "t1") (name . "Bash")
                                 (input . ((command . "make test")))))
                      (funcall said "p1" `[((type . "tool_result") (tool_use_id . "t1")
                                            (content . ,(make-string 700 ?x)))])
                      ;; Grew by 600: 300 written, 300 for what it printed.
                      (funcall model "m2" 10600 50 0 '((type . "text") (text . "Done.")))
                      `((type . "system") (subtype . "compact_boundary")
                        (timestamp . ,(format-time-string "%FT%T.000Z" (+ began 30) t))
                        (compactMetadata . ((preTokens . 10650))))
                      (funcall said "p1" (make-string 500 ?s) '(isCompactSummary . t))
                      (funcall said "p2" "Now the docs")
                      ;; 10200 read: the system's 9998, the prompt's 4, and
                      ;; so 198 for what the summary left.
                      (funcall model "m3" 10200 100 0
                               '((type . "tool_use") (id . "t2") (name . "Read")
                                 (input . ((file_path . "/src/proj/README.md"))))
                               '((type . "tool_use") (id . "t3") (name . "Bash")
                                 (input . ((command . "cat /src/proj/README.md")))))
                      (funcall said "p2" `[((type . "tool_result") (tool_use_id . "t2")
                                            (content . ,(make-string 600 ?r)))
                                           ((type . "tool_result") (tool_use_id . "t3")
                                            (content . ,(make-string 600 ?r)))])
                      ;; Grew by 500: 100 written, 200 for what each read.
                      (funcall model "m4" 10700 20 0 '((type . "text") (text . "Ok.")))))
              (insert (json-serialize entry) "\n")))
          (let ((vigil-status-tests--detail t))
            (vigil-status-tests--in-buffer
              ;; The status says how big it is, and which key says of what.
              (should (string-match-p "^Context +11k tokens +x says of what$" (buffer-string)))
              (should (string-match-p "b Build .*x Context" tab-line-format))
              (vigil-status-show-context)
              (let ((text (buffer-string)))
                (should (string-match-p "^Context +11k tokens now$" text))
                (should (string-match-p "^Summarized +at [^\n]+, from 11k to 10k$" text))
                ;; What every request read, all together.
                (should (string-match-p "^Carried +[0-9]+k over [0-9]+ requests$" text))
                ;; A bar of it, mostly the system's, and a line a sector.
                (should (string-match-p "^  ═+▞+░+$" text))
                (should (string-match-p "^  ═ +System +10k +93% +the system prompt" text))
                (should (string-match-p "^  ░ +Read +500 +5% " text))
                (should (string-match-p "^  ▞ +Summary +198 +2% " text))
                (should (string-match-p "^  ▌ +Prompts +4 +<1% " text))
                ;; What each prompt added, the last first, and between them
                ;; where it was summarized.
                (should (string-match-p
                         (concat "^ +2 +[^\n]+ 11k +\\+722 +▞+▐?░+ +Now the docs\n"
                                 " +summarized at [^\n]+, from 11k to 10k\n"
                                 " +1 +[^\n]+ 11k +\\+652 +▐+┄+█+ +Fix it$")
                         text))
                ;; The biggest in it now: nothing of what was summarized away.
                (should (string-match-p "^The biggest in it now  6 of 6$" text))
                (should-not (string-match-p "make test" text))
                (should-not (string-match-p " $" text))
                (should (<= (apply #'max (mapcar #'string-width (split-string text "\n")))
                            120)))
              ;; It lands on the biggest sector: what is of it is beside.
              (should (equal (vigil-status--thing) '(sector . system)))
              (re-search-forward "^  ░ +Read")
              (should (equal (vigil-status--thing) '(sector . read)))
              (with-current-buffer (vigil-status--detail-draw (vigil-status--thing))
                (let ((text (buffer-string)))
                  (should (string-match-p "Read .*500 tokens .*5%% of the context .*2 things"
                                          header-line-format))
                  ;; The file both read, however each named it: twice, under
                  ;; the second prompt.
                  (should (string-match-p "^By file: 1 file, " text))
                  (should (string-match-p "^ +500 +500 +2 +2 +[^\n]*/src/proj/README\\.md$" text))
                  (should (string-match-p "^Each: 2 things, the biggest first$" text))
                  (should (string-match-p "^ +2[0-9][0-9] +2[0-9][0-9] +░ +Read +2 +Bash cat /src/proj/README\\.md$"
                                          text)))
                ;; A file's line names it, and a call's line is its call's.
                (goto-char (point-min))
                (re-search-forward "^ +500 +500 +2 ")
                (should (equal (get-text-property (point) 'vigil-status-path)
                               "/src/proj/README.md"))
                (should-not (get-text-property (point) 'vigil-status-call))
                (search-forward "Bash cat")
                (should (equal (get-text-property (point) 'vigil-status-call) "t3"))
                (should (equal (get-text-property (point) 'vigil-status-path)
                               "/src/proj/README.md")))
              ;; A prompt: what that added is beside.
              (re-search-forward "^ +2 +[^\n]+Now the docs")
              (should (equal (vigil-status--thing) '(context . 2)))
              (with-current-buffer (vigil-status--detail-draw (vigil-status--thing))
                (should (string-match-p "Prompt 2 .*added 722 .*11k after it" header-line-format))
                (should (string-match-p "^  ░ +Read +500 +69% " (buffer-string))))
              (vigil-status-next-heading)
              (should (equal (vigil-status--thing) '(context . 1)))
              (with-current-buffer (vigil-status--detail-draw (vigil-status--thing))
                (let ((text (buffer-string)))
                  (should (string-match-p "Prompt 1 .*added 652 .*11k after it" header-line-format))
                  (should (string-match-p "^  █ +Commands +500 +77% " text))
                  (should (string-match-p "^  ┄ +Thinking +100 +15% " text))
                  (should (string-match-p "^In it now +none of it: it was summarized away$" text))
                  (should (string-match-p
                           "^ +500 +[0-9]+ +█ +Commands +Bash make test +since summarized away$" text)))
                ;; A call's line is its call's.
                (goto-char (point-min))
                (search-forward "make test")
                (should (equal (get-text-property (point) 'vigil-status-call) "t1")))
              ;; From a command in the context, the list of commands is at it;
              ;; one that only looked is listed for it.
              (goto-char (point-min))
              (re-search-forward "Bash cat /src")
              (should (equal (get-text-property (point) 'vigil-status-call) "t3"))
              (should-not vigil-status--looks)
              (vigil-status-show-commands)
              (should (eq vigil-status--view 'commands))
              (should vigil-status--looks)
              (should (equal (get-text-property (point) 'vigil-status-call) "t3"))
              ;; Without the window beside, a sector's things are under its
              ;; line, folded.
              (vigil-status-toggle-detail)
              (vigil-status-show-context)
              (goto-char (point-min))
              (re-search-forward "^  ░ +Read")
              (let ((fold (vigil-ui-fold-here)))
                (should (vigil-ui-folded-p fold))
                (vigil-status-act)
                (should-not (vigil-ui-folded-p fold)))
              (should (string-match-p "^    By file: 1 file, " (buffer-string)))
              (vigil-status-toggle-detail)
              (vigil-status-show-context)
              ;; A conversation whose file is gone: that is said.
              (delete-file transcript)
              (vigil-status-refresh)
              (should (string-match-p "Nothing is known of this session's context"
                                      (buffer-string))))))
      (delete-directory vigil-directory t)
      (clrhash vigil-tokens--ledgers)
      (vigil-survey-forget))))

(ert-deftest vigil-status-tells-a-look-from-a-command ()
  "A command that only reads is a look: by its words, and by what it did."
  (dolist (command '("cat a | grep b" "sed -n 1,5p f; git log --oneline -3"
                     "git -c core.x=1 status" "grep x f 2>/dev/null" "ls && wc -l f"
                     "grep x f 2>&1 | head"))
    (should (vigil-purpose-looks-p command)))
  ;; What its words show it writes; what a script does, they do not.
  (dolist (command '("echo hi > out.txt" "sed -i s/a/b/ f" "rm -rf /tmp/x" "cp a b"
                     "cat a | tee b"))
    (should (vigil-purpose-writes-p command)))
  (dolist (command '("cat a > /dev/null" "python3 gen.py" "make test" "git commit -m x"
                     "python3 - <<'EOF'\nopen('b.el','w')\nEOF" "grep x f 2>&1" nil))
    (should-not (vigil-purpose-writes-p command)))
  (should (eq (vigil-status--kind
               (vigil-survey-step--make :id "w" :kind 'command :command "cp a b"))
              'wrote))
  (dolist (command '("sed -i s/a/b/ f" "git commit -m x" "echo hi > out.txt"
                     "python3 - <<'EOF'\nprint(1)\nEOF" "emacs --batch -l t.el"
                     "find . -name x -delete" "bin/vigil doctor | head"
                     "cd /tmp && rm -rf x" "" nil))
    (should-not (vigil-purpose-looks-p command)))
  ;; One that looks like a look, and after which the files differed, is not.
  (let ((call (vigil-survey-step--make :id "c9" :kind 'command :command "cat a"))
        (vigil-status--wrote (make-hash-table :test #'equal)))
    (should (eq (vigil-status--kind call) 'look))
    (puthash "c9" t vigil-status--wrote)
    (should (eq (vigil-status--kind call) 'wrote))))

(ert-deftest vigil-status-leaves-looks-out-of-the-commands ()
  "The list of commands is of those that ran; those that looked are counted,
and listed when asked for."
  (skip-unless (executable-find "git"))
  (vigil-status-tests--with-session
    (vigil-status-tests--write
     "proj.1" 1 (vigil-status-tests--call
                 "PostToolUse" "Bash" "c4"
                 '((command . "grep -n TODO src/*.py") (description . "Find the to-dos"))
                 '(tool_response . ((stdout . "")))))
    (vigil-status-tests--in-buffer
      (should (string-match-p "^Calls +5: 3 commands, 1 look, 1 edit; 1 reported no end$"
                              (buffer-string)))
      (vigil-status-show-commands)
      (let ((text (buffer-string)))
        (should (string-match-p "^Commands +3, " text))
        (should (string-match-p "^Looks +1 more only looked, and are left out" text))
        (should-not (string-match-p "Find the to-dos" text)))
      (vigil-status-toggle-looks)
      (let ((text (buffer-string)))
        (should (string-match-p "^Commands +4, " text))
        (should (string-match-p " look +Find the to-dos$" text))
        (should (string-match-p "^For +1 look   1 test   2 run$" text))
        (should (string-match-p " test +Run the tests$" text))
        (should (string-match-p " run +no end +\\./lint$" text))))))

(ert-deftest vigil-status-counts-what-the-commands-used ()
  "The programs view: each program the commands ran, and each script one was
given, with how often and for how long; the commands that used it, under
its line and beside the list; and the agent's own tools."
  (skip-unless (executable-find "git"))
  (vigil-status-tests--with-session
    (vigil-status-tests--write
     "proj.1" 1 (vigil-status-tests--call
                 "PreToolUse" "Bash" "c4" '((command . "timeout 60 make test | tail -3"))))
    (vigil-status-tests--write
     "proj.1" 7 (vigil-status-tests--call
                 "PostToolUse" "Bash" "c4" '((command . "timeout 60 make test | tail -3"))
                 '(tool_response . ((stdout . "ok")))))
    (vigil-status-tests--in-buffer
      (should (eq (lookup-key vigil-status-mode-map "m") #'vigil-status-show-programs))
      (vigil-status-show-programs)
      (should (eq vigil-status--view 'programs))
      (should (string-match-p "m Programs" tab-line-format))
      (let ((text (buffer-string)))
        (should (string-match-p "^Programs +5, in 4 commands that took " text))
        (should (string-match-p "^Order +most used first +D changes it$" text))
        ;; `make test' twice, 3 and 7 seconds: the most used is first.
        (should (string-match-p "Program +Where\n +2 +10s +[<0-9]+% +10s +5\\.0s +7\\.0s +make\\b" text))
        ;; What a wrapper ran, and what it was piped to, are used too.
        (should (string-match-p "^ +1 +7\\.0s +[<0-9]+% +7\\.0s +7\\.0s +7\\.0s +timeout\\b" text))
        (should (string-match-p "^ +1 +7\\.0s +7\\.0s +7\\.0s +tail\\b" text))
        ;; One named by where it is in the project is named so.
        (should (string-match-p "^ +1 [^\n]* lint *$" text))
        ;; The agent's tools: every call.
        (should (string-match-p "^Agent tools$" text))
        (should (string-match-p "^ +4 +[^\n]+ +Bash$" text))
        (should (string-match-p "^ +1 +[^\n]* +Edit$" text)))
      ;; Under a program's line, the commands that used it, the longest first.
      (goto-char (point-min))
      (re-search-forward " make\\b")
      (should (equal (get-text-property (point) 'vigil-status-program) "make"))
      (should (vigil-ui-fold-here))
      (vigil-status-act)
      (should (string-match-p
               "make\\b[^\n]*\n +# +When +Took +Command\n +2 +[^\n]+ 7\\.0s +timeout 60 make test | tail -3\n +1 +[^\n]+ 3\\.0s +Run the tests\n"
               (buffer-string)))
      (forward-line 2)
      (should (equal (get-text-property (point) 'vigil-status-call) "c4"))
      ;; By how long its commands took: the same here, and `D' says so.
      (vigil-status-by-duration)
      (should (eq vigil-status--view 'programs))
      (should (string-match-p "^Order +longest led first" (buffer-string))))
    ;; Beside the list, the program at point is its commands.
    (let ((vigil-status-tests--detail t))
      (vigil-status-tests--in-buffer
        (vigil-status-show-programs)
        (goto-char (point-min))
        (re-search-forward " make\\b")
        (should (equal (vigil-status--thing) '(program . "make")))
        ;; Nothing is under its line then.
        (should-not (string-match-p "Run the tests" (buffer-string)))
        (with-current-buffer (vigil-status--detail-draw (vigil-status--thing))
          (let ((text (buffer-string)))
            (should (string-match-p "make .*in 2 commands .*10s in all" header-line-format))
            (should (string-match-p "^Took +10s in all, 5\\.0s each on average, 7\\.0s at most$"
                                    text))
            (should (string-match-p "^Led +2 commands, 10s$" text))
            (should (string-match-p "^With +timeout 1 +tail 1$" text))
            (should (string-match-p "^Commands  longest first$" text))
            (should (string-match-p "^ +2 +[^\n]+ 7\\.0s +timeout 60 make test | tail -3$" text)))
          (goto-char (point-min))
          (search-forward "Run the tests")
          (should (equal (get-text-property (point) 'vigil-status-call) "c1")))))))

(ert-deftest vigil-status-shows-what-was-done-again ()
  "The rework view: the commands run more than once and how many runs failed,
and the files written more than once with how many lines were written."
  (skip-unless (executable-find "git"))
  (vigil-status-tests--with-session
    (let ((edit (lambda (seconds id text)
                  (vigil-status-tests--write
                   "proj.1" seconds
                   (vigil-status-tests--call
                    "PostToolUse" "Edit" id
                    `((file_path . ,(concat root "c.txt")) (old_string . "x")
                      (new_string . ,text))
                    '(tool_response . ((ok . t))))))))
      (vigil-status-tests--write
       "proj.1" 1 (vigil-status-tests--call "PreToolUse" "Bash" "c4" '((command . "make test"))))
      (vigil-status-tests--write
       "proj.1" 4 (append (vigil-status-tests--call
                           "PostToolUseFailure" "Bash" "c4" '((command . "make test")))
                          '((error . "Exit code 2"))))
      (funcall edit 1 "e2" "one\ntwo\nthree\n")
      (vigil-status-tests--write
       "proj.1" 1 (vigil-status-tests--call
                   "PostToolUse" "Write" "e3"
                   `((file_path . ,(concat root "new.txt")) (content . "only once\n"))
                   '(tool_response . ((ok . t))))))
    (vigil-status-tests--in-buffer
      (should (eq (lookup-key vigil-status-mode-map "e") #'vigil-status-show-rework))
      (vigil-status-show-rework)
      (should (string-match-p "e Rework" tab-line-format))
      (let ((text (buffer-string)))
        ;; `make test' under both prompts: 3 and 4 seconds, the second failed.
        (should (string-match-p "^Rerun +1 command · 2 runs · 1 failed · 7\\.0s$" text))
        (should (string-match-p
                 "^Commands run again\n +Runs +Failed +Took +Prompts +Command\n +2 +1 +7\\.0s +1 2 +make test$"
                 text))
        ;; c.txt was edited twice, the second writing three lines; a file
        ;; written once is not rework.
        (should (string-match-p "^Rewritten +1 file · 3 lines written" text))
        (should (string-match-p
                 "^Files written again\n +Edits +Written +Stands +Prompts +File\n +2 +3 [^\n]*c\\.txt$"
                 text))
        (should-not (string-match-p "new\\.txt" text))
        (should-not (string-match-p "serve\\|lint" text)))
      ;; A line is its command's last run.
      (goto-char (point-min))
      (re-search-forward "make test$")
      (should (equal (get-text-property (1- (point)) 'vigil-status-call) "c4")))
    ;; How many lines an edit writes.
    (should (= (vigil-survey--written '((content . "a\nb\n"))) 2))
    (should (= (vigil-survey--written '((new_string . "a"))) 1))
    (should (= (vigil-survey--written '((edits . (((new_string . "a\nb")) ((new_string . "c")))))) 3))
    (should (= (vigil-survey--written '((new_string . ""))) 0))
    (should-not (vigil-survey--written '((command . "ls"))))))

(ert-deftest vigil-status-lays-a-command-out-to-be-read ()
  "A command shown whole is laid out by shfmt and highlighted, the program
inside it under it; one with no description is listed as itself, on a line.
What is copied is the command as it was given."
  (skip-unless (executable-find "shfmt"))
  (let ((command "cd src && grep -rn TODO . | sort | uniq -c | sort -rn | head -20 && python3 -c 'import sys\nprint(sys.version)'"))
    (with-temp-buffer
      (vigil-status--insert-command command "c1")
      (let ((text (buffer-string)))
        ;; A long chain is broken before its operators, and the Python is
        ;; taken out to a block of its own.
        (should (string-match-p "^cd src" text))
        (should (string-match-p "\n +&& grep -rn TODO" text))
        (should (string-match-p "python3 -c ‹1›" text))
        (should (string-match-p "^import sys\n+print(sys.version)$" text))
        (should-not (string-match-p "python3 -c 'import" text)))
      ;; Highlighted as shell; and it copies as it was given.
      (goto-char (point-min))
      (should (get-text-property (point) 'face))
      (search-forward "grep")
      (should (equal (get-text-property (point) 'vigil-status-text) command))
      (should (equal (get-text-property (point) 'vigil-status-call) "c1")))
    ;; Listed: its agent's words where it said why, and else itself.
    (let ((said (vigil-survey-step--make :kind 'command :command "make test"
                                         :text "Run the tests"))
          (unsaid (vigil-survey-step--make :kind 'command :command "cd src && ls -la"
                                           :text "cd src && ls -la")))
      (should (equal (vigil-status--call-said said) "Run the tests"))
      (should (equal (substring-no-properties (vigil-status--call-said unsaid))
                     "cd src && ls -la"))
      (should (text-property-not-all 0 (length (vigil-status--call-said unsaid))
                                     'face nil (vigil-status--call-said unsaid))))
    ;; Without it, as it was given.
    (let ((vigil-status-tidy nil))
      (with-temp-buffer
        (vigil-status--insert-command command "c1")
        (should (string-match-p "python3 -c 'import sys" (buffer-string)))))))

(ert-deftest vigil-status-says-what-shellcheck-says ()
  "What shellcheck says of a command is under it; of a sound one, nothing."
  (skip-unless (executable-find "shellcheck"))
  (let ((notes (vigil-status-shellcheck-notes "for f in $(ls *.txt); do cat $f; done")))
    (should (cl-some (lambda (note) (equal (nth 4 note) "SC2045")) notes))
    (should (equal (nth 2 (car notes)) "error"))
    (should (= (car (car notes)) 1)))
  (should-not (vigil-status-shellcheck-notes "ls -la | head -3"))
  (should-not (let ((vigil-status-shellcheck nil))
                (vigil-status-shellcheck-notes "for f in $(ls *.txt); do cat $f; done")))
  (with-temp-buffer
    (vigil-status--insert-command "for f in $(ls *.txt); do cat $f; done" "c1")
    (should (string-match-p "^shellcheck, of the command as it was given\n +1:[0-9]+ +error +.*SC2045$"
                            (buffer-string)))))

(ert-deftest vigil-status-says-what-a-command-was-for-and-goes-by ()
  "Beside a command: what it was for and why, its programs, and what the
Python inside it does."
  (skip-unless (and (executable-find "git") (executable-find "shfmt")
                    (executable-find vigil-purpose-python)))
  (vigil-status-tests--with-session
    (vigil-status-tests--write
     "proj.1" 1 (vigil-status-tests--call
                 "PostToolUse" "Bash" "c5"
                 '((command . "python3 - <<'EOF'\nimport json\ns = open('a.py').read()\nassert 'f' in s\nopen('a.py', 'w').write(s)\nEOF\nmake test && git commit -qm done")
                   (description . "Change f, test and commit"))
                 '(tool_response . ((stdout . "12 passed in 0.3s")))))
    (let ((vigil-status-tests--detail t))
      (vigil-status-tests--in-buffer
        (with-current-buffer (vigil-status--detail-draw '(call . "c5"))
          (let ((text (buffer-string)))
            (should (string-match-p "^Change f, test and commit$" text))
            (should (string-match-p "^What it was for\n" text))
            ;; No snapshot says which files differed: the Python does.
            (should (string-match-p "^  code +a\\.py, by the Python inside it$" text))
            (should (string-match-p "^  test +make test: 12 passed in 0\\.3s$" text))
            (should (string-match-p "^  git +git commit$" text))
            (should (string-match-p "^Programs, where each is now\n" text))
            (should (string-match-p "^  git +.*/git$" text))
            (should (string-match-p "^Python: python3, from its standard input\n" text))
            (should (string-match-p "^  imports +json, of Python's own$" text))
            (should (string-match-p "^  writes +a\\.py$" text))
            (should (string-match-p "^  reads +a\\.py$" text))
            (should (string-match-p "^  asserts +1$" text))))
        ;; And in the list, in a word each: there the Python is not looked
        ;; into.
        (vigil-status-show-commands)
        (should (string-match-p " test git +Change f, test and commit$"
                                (buffer-string)))))))

(ert-deftest vigil-status-fills-text-and-leaves-it-as-written ()
  "A block is filled to its width, an item hanging under its words; what is
copied is the text as it was written."
  (should (equal (vigil-ui-fill "one two three four five six" 12)
                 "one two\nthree four\nfive six"))
  (should (equal (vigil-ui-fill "- one two three four\n```\na long line of code here\n```" 12)
                 "- one two\n  three four\n```\na long line of code here\n```"))
  (should (equal (vigil-ui-fill "| a table | is left | as it is |" 12)
                 "| a table | is left | as it is |"))
  (should (equal (vigil-ui-fill "averyveryverylongword then" 12)
                 "averyveryverylongword\nthen")))

(provide 'vigil-status-tests)
;;; vigil-status-tests.el ends here
