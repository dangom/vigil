;;; vigil-fork-tests.el --- Another conversation, from a point of one -*- lexical-binding: t; -*-

;; A conversation's file written the way Claude Code writes one, a Claude
;; Code that is a script of the test's own, and the repository of
;; vigil-codebase-fixture.el.
;;
;;   emacs -Q --batch -L emacs -l tests/vigil-fork-tests.el \
;;         -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'vigil-fork)
(require 'vigil-codebase-fixture
         (expand-file-name "vigil-codebase-fixture.el"
                           (file-name-directory (or load-file-name buffer-file-name))))

(defvar vigil-directory)

(defun vigil-fork-tests--transcript (file &optional summarized)
  "Write to FILE a conversation of three turns, p1, p2 and p3.
What a subagent said under p2, and what was handed back under h1, are in
it.  With SUMMARIZED, it was summarized between p2 and p3."
  (with-temp-file file
    (dolist (entry
             `(((type . "mode") (sessionId . "s1"))
               ((type . "user") (uuid . "u1") (promptId . "p1") (isSidechain . :false))
               ((type . "assistant") (uuid . "a1") (isSidechain . :false))
               ((type . "user") (uuid . "u2") (promptId . "p2") (isSidechain . :false))
               ((type . "assistant") (uuid . "a2") (isSidechain . :false))
               ((type . "assistant") (uuid . "side") (isSidechain . t))
               ((type . "user") (uuid . "u2b") (promptId . "h1") (isSidechain . :false))
               ((type . "assistant") (uuid . "a2b") (isSidechain . :false))
               ,@(and summarized
                      '(((type . "system") (subtype . "compact_boundary") (uuid . "c1")
                         (isSidechain . :false))))
               ((type . "user") (uuid . "u3") (promptId . "p3") (isSidechain . :false))
               ((type . "assistant") (uuid . "a3") (isSidechain . :false))))
      (insert (json-serialize entry) "\n"))))

(ert-deftest vigil-fork-finds-where-to-cut ()
  "A fork stops at the agent's last word before the point."
  (let ((file (make-temp-file "vigil-fork-test" nil ".jsonl")))
    (unwind-protect
        (progn
          (vigil-fork-tests--transcript file)
          (let ((entries (vigil-fork--entries file)))
            ;; A subagent's are not of the chain; what has no id is nothing.
            (should (equal (mapcar #'cadr entries)
                           '("u1" "a1" "u2" "a2" "u2b" "a2b" "u3" "a3")))
            ;; Before the first prompt there is nothing.
            (should-not (vigil-fork--cut entries "p1" "p2" 'before))
            (should (equal (plist-get (vigil-fork--cut entries "p2" "p3" 'before) :uuid)
                           "a1"))
            ;; After a turn's reply: through what was handed back in it.
            (should (equal (plist-get (vigil-fork--cut entries "p2" "p3" 'after) :uuid)
                           "a2b"))
            (should (equal (plist-get (vigil-fork--cut entries "p3" nil 'after) :uuid) "a3"))
            (should-not (plist-get (vigil-fork--cut entries "p2" "p3" 'after) :summarized))
            (should-error (vigil-fork--cut entries "gone" nil 'after)))
          ;; Summarized since: the point is in the file, and not in the chain.
          (vigil-fork-tests--transcript file t)
          (let* ((entries (vigil-fork--entries file))
                 (cut (vigil-fork--cut entries "p2" "p3" 'after)))
            (should (plist-get cut :summarized))
            (should-not (plist-get (vigil-fork--cut entries "p3" nil 'after) :summarized))
            ;; The copy is the file up to and with that line.
            (let ((copy (vigil-fork--copy file (plist-get cut :line))))
              (unwind-protect
                  (should (equal (mapcar #'cadr (vigil-fork--entries copy))
                                 '("u1" "a1" "u2" "a2" "u2b" "a2b")))
                (delete-file copy)))))
      (delete-file file))))

(ert-deftest vigil-fork-knows-the-ways-each-program-has ()
  "Claude Code: by the message to stop after, by a copy, by a digest.  pi: a digest."
  (let ((file (make-temp-file "vigil-fork-test" nil ".jsonl"))
        (said (list (list :index 1
                          :prompt (vigil-survey-step--make :text "The first")
                          :reply (vigil-survey-step--make :text "Done one.")))))
    (unwind-protect
        (progn
          (vigil-fork-tests--transcript file t)
          (let* ((point (lambda (cut)
                          (list :agent "claude" :conversation "s1" :transcript file
                                :cut cut :said said)))
                 (now (vigil-fork--claude-ways
                       (funcall point '(:uuid "a3" :line 11 :summarized nil))
                       'whole "Hello" nil))
                 (then (vigil-fork--claude-ways
                        (funcall point '(:uuid "a1" :line 3 :summarized t))
                        'summary "Hello" t))
                 (copies (delq nil (mapcar (lambda (way) (plist-get way :delete))
                                           (append now then)))))
            (unwind-protect
                (progn
                  ;; Still of the conversation: all three, the best first.
                  (should (equal (mapcar (lambda (way) (plist-get way :how)) now)
                                 '(whole whole digest)))
                  (should (equal (plist-get (car now) :arguments)
                                 '("-p" "Hello" "--output-format" "json" "--resume" "s1"
                                   "--resume-session-at" "a3" "--fork-session"
                                   "--max-turns" "1")))
                  ;; Summarized since: no message to stop after, and a copy.
                  (should (equal (mapcar (lambda (way) (plist-get way :how)) then)
                                 '(summary digest)))
                  (let ((arguments (plist-get (car then) :arguments))
                        (copy (plist-get (car then) :delete)))
                    ;; Summarized as it is made; a question is answered with tools.
                    (should (equal (seq-take arguments 2) '("-p" "/compact Hello")))
                    (should (equal (cadr (member "--resume" arguments)) copy))
                    (should (member "--allowedTools" arguments))
                    (should-not (member "--resume-session-at" arguments))
                    (should (equal (mapcar #'cadr (vigil-fork--entries copy))
                                   '("u1" "a1"))))
                  ;; A digest resumes nothing, and says what was said.
                  (let ((arguments (plist-get (car (last then)) :arguments)))
                    (should-not (member "--resume" arguments))
                    (should (string-match-p "## Prompt 1\n\nThe first\n\n### Reply\n\nDone one\\."
                                            (cadr arguments)))
                    (should (string-suffix-p "\n\nHello" (cadr arguments))))
                  (should (equal (vigil-fork--claude-read
                                  "noise\n{\"session_id\":\"n1\",\"result\":\"Forked.\"}")
                                 '("n1" . "Forked.")))
                  (should-not (vigil-fork--claude-read
                               "{\"session_id\":\"n1\",\"is_error\":true}"))
                  (should-not (vigil-fork--claude-read "error: unknown option")))
              (mapc #'delete-file copies)))
          ;; pi: a new session under an id of vigil's choosing, given the digest.
          (let* ((ways (vigil-fork--pi-ways (list :agent "pi" :said said) 'whole "Hello" nil))
                 (way (car ways)))
            (should (= (length ways) 1))
            (should (eq (plist-get way :how) 'digest))
            (should (equal (seq-take (plist-get way :arguments) 3)
                           (list "-p" "--session-id" (plist-get way :id))))
            (should (string-match-p "\\`[0-9a-f-]\\{36\\}\\'" (plist-get way :id)))
            (should (equal (funcall (plist-get way :read) " ok \n")
                           (cons (plist-get way :id) "ok")))
            (should (equal (vigil-fork--pi-resume "x") '("pi" "--session" "x")))))
      (delete-file file))))

(ert-deftest vigil-fork-digests-a-long-conversation-from-its-end ()
  "The last turns whole; of those before, what was asked."
  (let* ((turn (lambda (index)
                 (list :index index
                       :prompt (vigil-survey-step--make
                                :text (format "Ask %d\nwith more" index))
                       :reply (vigil-survey-step--make :text (make-string 100 ?r)))))
         (point (list :said (mapcar turn '(1 2 3))))
         (vigil-fork-digest-limit 320)
         (digest (vigil-fork-digest point)))
    (should (string-match-p "- Prompt 1: Ask 1$" digest))
    (should-not (string-match-p "## Prompt 1" digest))
    (should (string-match-p "## Prompt 2\n\nAsk 2\nwith more" digest))
    (should (string-match-p "## Prompt 3" digest))
    (should (< (string-match "- Prompt 1" digest) (string-match "## Prompt 2" digest)))))

(ert-deftest vigil-fork-makes-a-worktree-with-the-files-as-they-were ()
  "On a branch of its own: what was not committed then is not committed there."
  (skip-unless (executable-find "git"))
  (vigil-codebase-tests--with-repository
    (let* ((vigil-git--environment '("GIT_CONFIG_GLOBAL=/dev/null"
                                     "GIT_CONFIG_SYSTEM=/dev/null"))
           (vigil-fork-copy-files '(".env" "absent"))
           (git (lambda (&rest args)
                  (string-trim (or (apply #'vigil-git root args) ""))))
           snapshot directory)
      ;; The files as they are: b.el changed and d.sh made, neither committed.
      (vigil-codebase-tests--write root "e.txt" "made at the point\n")
      (let ((process-environment
             (cons (concat "GIT_INDEX_FILE=" (make-temp-name
                                              (expand-file-name "idx" temporary-file-directory)))
                   process-environment)))
        (vigil-codebase-tests--git root "add" "-A")
        (setq snapshot
              (let ((default-directory root)
                    (process-environment
                     (append '("GIT_AUTHOR_NAME=T" "GIT_AUTHOR_EMAIL=t@example.org"
                               "GIT_COMMITTER_NAME=T" "GIT_COMMITTER_EMAIL=t@example.org")
                             process-environment)))
                (string-trim
                 (shell-command-to-string
                  "git commit-tree -m snapshot \"$(git write-tree)\"")))))
      (should (string-match-p "\\`[0-9a-f]\\{40\\}\\'" snapshot))
      ;; Since then: the file is gone, and another is ignored and needed.
      (delete-file (expand-file-name "e.txt" root))
      (vigil-codebase-tests--write root ".env" "KEY=1\n")
      (setq directory (vigil-fork-worktree root snapshot nil "fork-p2"))
      (should (equal directory (expand-file-name ".worktrees/fork-p2" root)))
      (should (equal (with-temp-buffer
                       (insert-file-contents (expand-file-name "e.txt" directory))
                       (buffer-string))
                     "made at the point\n"))
      (should (file-exists-p (expand-file-name "d.sh" directory)))
      (should (file-exists-p (expand-file-name ".env" directory)))
      (let ((default-directory directory))
        (should (equal (funcall git "-C" directory "rev-parse" "--abbrev-ref" "HEAD")
                       "fork-p2"))
        ;; Begun where the repository stands, and nothing of it committed.
        (should (equal (funcall git "-C" directory "rev-parse" "HEAD")
                       (funcall git "rev-parse" "HEAD")))
        (let ((status (funcall git "-C" directory "status" "--porcelain")))
          (should (string-match-p "M b\\.el" status))
          (should (string-match-p "\\?\\? e\\.txt" status))
          (should (string-match-p "\\?\\? d\\.sh" status))))
      ;; The repository does not see it, and it is not made twice.
      (should-not (string-match-p "worktrees" (funcall git "status" "--porcelain")))
      (should-error (vigil-fork-worktree root snapshot nil "fork-p2")))))

(defmacro vigil-fork-tests--with-session (&rest body)
  "Run BODY with the session \"proj.1\" reported, of two turns, p1 and p2.
`root' is the fixture's repository, `transcript' its conversation's file,
`turns' its turns, and `claude' a script that stands for Claude Code: it
writes where it ran, as whom and what it was told to the file `told', one
run after another, and prints what one prints -- unless it was told a word
that is in the file `refused', which it will not have."
  (declare (indent 0))
  `(vigil-codebase-tests--with-repository
     (let* ((vigil-directory (make-temp-file "vigil-fork" t))
            (process-environment (cons (concat "XDG_DATA_HOME=" vigil-directory)
                                       process-environment))
            (transcript (expand-file-name "s1.jsonl" vigil-directory))
            (told (expand-file-name "told" vigil-directory))
            (refused (expand-file-name "refused" vigil-directory))
            (claude (expand-file-name "claude" vigil-directory))
            (vigil-fork-harnesses
             `(("claude" :program ,claude :ways vigil-fork--claude-ways
                :resume vigil-fork--claude-resume)))
            (time (- (float-time) 600))
            (write (lambda (name seconds report)
                     (let ((file (expand-file-name name (expand-file-name
                                                         "proj.1" vigil-directory))))
                       (make-directory (file-name-directory file) t)
                       (with-temp-file file
                         (insert (json-serialize
                                  (append report
                                          `((session_id . "s1") (cwd . ,root)
                                            (transcript_path . ,transcript))))))
                       (set-file-times file (seconds-to-time (cl-incf time seconds)))))))
       (vigil-survey-forget)
       (unwind-protect
           (progn
             (vigil-fork-tests--transcript transcript)
             (with-temp-file refused)
             (with-temp-file claude
               (insert "#!/bin/sh\n"
                       "printf '%s\\n' \"== $PWD\" \"as $VIGIL_SESSION\" \"$@\" >> "
                       (shell-quote-argument told) "\n"
                       "for word in \"$@\"; do\n"
                       "  if grep -qxF -- \"$word\" " (shell-quote-argument refused)
                       "; then echo \"error: unknown option $word\" >&2; exit 1; fi\n"
                       "done\n"
                       "echo 'a line that is no answer'\n"
                       "echo '{\"session_id\":\"new-1\",\"result\":\"Forked.\",\"is_error\":false}'\n"))
             (set-file-modes claude #o755)
             (funcall write "1.json" 0 '((hook_event_name . "UserPromptSubmit")
                                         (prompt . "The first") (prompt_id . "p1")))
             (funcall write "2.json" 5 '((hook_event_name . "Stop")
                                         (last_assistant_message . "Done one.")))
             (funcall write "3.json" 60 '((hook_event_name . "UserPromptSubmit")
                                          (prompt . "The second") (prompt_id . "p2")))
             (funcall write "4.json" 5 '((hook_event_name . "Stop")
                                         (last_assistant_message . "Done two.")))
             (let ((turns (vigil-status-turns "proj.1")))
               ,@body))
         (delete-directory vigil-directory t)
         (vigil-survey-forget)))))

(defun vigil-fork-tests--wait ()
  "Wait for every run that makes a fork to end, and for what follows it."
  (let ((tries 0))
    (while (and (get-process "vigil-fork") (< (cl-incf tries) 400))
      (accept-process-output nil 0.05))
    (accept-process-output nil 0.05)))

(defun vigil-fork-tests--told (file)
  "What the script was told in each of its runs, as FILE has it: lists of words."
  (mapcar (lambda (run) (split-string run "\n" t))
          (cdr (split-string (with-temp-buffer (insert-file-contents file)
                                               (buffer-string))
                             "^== "))))

(ert-deftest vigil-fork-makes-a-fork-and-says-where-it-came-from ()
  "The point of a session; the run that forks it; what opens it; its origin."
  (skip-unless (executable-find "git"))
  (require 'vigil-status-session)
  (vigil-fork-tests--with-session
    (let* ((point (vigil-fork-point "proj.1" turns 2 'before))
           (opened nil)
           (vigil-fork-launch-function (lambda (fork) (setq opened fork))))
      (should (equal (plist-get point :conversation) "s1"))
      (should (equal (plist-get point :agent) "claude"))
      (should (equal (plist-get (plist-get point :cut) :uuid) "a1"))
      (should (equal (mapcar (lambda (turn) (plist-get turn :index)) (plist-get point :said))
                     '(1)))
      (should (equal (plist-get (plist-get (vigil-fork-point "proj.1" turns 1 'after) :cut)
                                :uuid)
                     "a1"))
      ;; On the files as they are: no snapshot, no worktree.
      (should (vigil-fork-start point 'whole root nil nil))
      (vigil-fork-tests--wait)
      (should (equal (plist-get opened :id) "new-1"))
      (should (equal (plist-get opened :host) "proj.1"))
      (should (eq (plist-get opened :how) 'whole))
      (should (equal (plist-get opened :command) (list claude "--resume" "new-1")))
      (should-not (plist-get opened :branch))
      (should (equal (file-name-as-directory (plist-get opened :directory))
                     (file-name-as-directory root)))
      (let ((said (car (vigil-fork-tests--told told))))
        (should (equal (cadr (member "--resume-session-at" said)) "a1"))
        (should (member "--fork-session" said))
        (should (equal (cadr (member "--max-turns" said)) "1"))
        ;; It reports under a name of its own: the session's, and the fork's.
        (should (equal (cadr said) (concat "as " (plist-get opened :name))))
        (should (string-match-p "\\`proj\\.1\\.fork-p2-[0-9-]+\\'" (plist-get opened :name))))
      ;; Nothing here starts an agent: the command that does is said.
      (let ((kill-ring nil))
        (should (vigil-fork-launch opened))
        (should (string-match-p
                 (concat "\\`cd .* && VIGIL_SESSION=proj\\.1\\.fork-p2-[0-9-]+ "
                         (regexp-quote claude) " --resume new-1\\'")
                 (car kill-ring))))
      ;; The fork reports under whatever name, and is known for one.
      (let ((file (expand-file-name "fork.1/1.json" vigil-directory)))
        (make-directory (file-name-directory file) t)
        (with-temp-file file
          (insert (json-serialize '((hook_event_name . "SessionStart")
                                    (session_id . "new-1"))))))
      (let ((origin (vigil-fork-origin "fork.1")))
        (should (equal (plist-get origin :host) "proj.1"))
        (should (= (plist-get origin :turn) 2))
        (should (eq (plist-get origin :where) 'before))
        (should (eq (plist-get origin :kind) 'fork)))
      (should (equal (vigil-fork-origin-said "fork.1")
                     "forked from proj.1, before prompt 2"))
      (should (equal (vigil-fork-origin-said "fork.1" t) "fork of proj.1 #2"))
      (should-not (vigil-fork-origin "proj.1"))
      ;; Before the first prompt there is nothing to fork.
      (should (vigil-fork-empty-p (vigil-fork-point "proj.1" turns 1 'before)))
      (should-not (vigil-fork-start (vigil-fork-point "proj.1" turns 1 'before)
                                    'whole root nil nil)))))

(ert-deftest vigil-fork-takes-the-next-way-when-one-is-refused ()
  "A way the program no longer has costs that way, and not the fork."
  (skip-unless (executable-find "git"))
  (require 'vigil-status-session)
  (vigil-fork-tests--with-session
    (let* ((point (vigil-fork-point "proj.1" turns 2 'after))
           (opened nil)
           (vigil-fork-launch-function (lambda (fork) (setq opened fork))))
      ;; No stopping after a message: a copy of the file up to there.
      (with-temp-file refused (insert "--resume-session-at\n"))
      (vigil-fork-start point 'summary root nil nil)
      (vigil-fork-tests--wait)
      (should (eq (plist-get opened :how) 'summary))
      (let* ((runs (vigil-fork-tests--told told))
             (copy (cadr (member "--resume" (cadr runs)))))
        (should (= (length runs) 2))
        (should (member "--resume-session-at" (car runs)))
        (should-not (member "--resume-session-at" (cadr runs)))
        (should (string-match-p "vigil-fork-.*\\.jsonl\\'" copy))
        ;; The summary is asked for as the fork is made; the copy is not kept.
        (should (cl-some (lambda (word) (string-prefix-p "/compact " word)) (cadr runs)))
        (should-not (file-exists-p copy)))
      ;; No forking at all: what vigil has of it, to a new conversation.
      (delete-file told)
      (setq opened nil)
      (with-temp-file refused (insert "--fork-session\n"))
      (vigil-fork-start point 'whole root nil nil)
      (vigil-fork-tests--wait)
      (should (eq (plist-get opened :how) 'digest))
      (let ((runs (vigil-fork-tests--told told)))
        (should (= (length runs) 3))
        (should-not (member "--resume" (car (last runs))))
        (should (cl-some (lambda (word) (string-match-p "\\`## Prompt 2" word))
                         (car (last runs)))))
      (should (eq (plist-get (progn
                               (let ((file (expand-file-name "fork.2/1.json" vigil-directory)))
                                 (make-directory (file-name-directory file) t)
                                 (with-temp-file file
                                   (insert (json-serialize '((session_id . "new-1"))))))
                               (vigil-fork-origin "fork.2"))
                             :how)
                  'digest))
      ;; Nothing works: it says so, and opens nothing.
      (setq opened nil)
      (with-temp-file refused (insert "-p\n"))
      (vigil-fork-start point 'whole root nil nil)
      (vigil-fork-tests--wait)
      (should-not opened))))

(ert-deftest vigil-fork-asks-a-question-aside ()
  "A fork answers, in a buffer of its own; the session is not asked."
  (skip-unless (executable-find "git"))
  (require 'vigil-status-session)
  (vigil-fork-tests--with-session
    (let* ((point (vigil-fork-point "proj.1" turns 2 'after))
           (buffer (save-window-excursion (vigil-fork-ask point root "Why so?"))))
      (unwind-protect
          (progn
            (with-current-buffer buffer
              (should (string-match-p "Asking" (buffer-string))))
            (vigil-fork-tests--wait)
            (with-current-buffer buffer
              (should (string-match-p "Why so\\?" (buffer-string)))
              (should (string-match-p "Forked\\." (buffer-string)))
              (should (string-match-p "--resume new-1" (buffer-string))))
            (let ((said (car (vigil-fork-tests--told told))))
              (should (member "Why so?" said))
              (should (string-match-p "\\`as proj\\.1\\.aside-p2-" (cadr said)))
              (should (equal (cadr (member "--resume-session-at" said)) "a3"))
              (should (equal (cadr (member "--allowedTools" said)) "Read,Grep,Glob"))))
        (kill-buffer buffer)))))

(provide 'vigil-fork-tests)
;;; vigil-fork-tests.el ends here
