;;; vigil-snapshot-tests.el --- What changed after a prompt -*- lexical-binding: t; -*-

;; The repository and the archive of vigil-codebase-fixture.el, and
;; snapshots of it taken by bin/vigil as its hook takes them.
;;
;;   emacs -Q --batch -L emacs -l tests/vigil-snapshot-tests.el \
;;         -f ert-run-tests-batch-and-exit
;;
;; With Magit and what it needs on the load path, nothing is skipped.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'vigil-snapshot)
(require 'vigil-codebase-fixture
         (expand-file-name "vigil-codebase-fixture.el"
                           (file-name-directory (or load-file-name buffer-file-name))))

(defconst vigil-snapshot-tests--program
  (expand-file-name "../bin/vigil"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "The vigil of this checkout.")

(defconst vigil-snapshot-tests--magit (require 'magit nil t)
  "Whether Magit is there to be tried.")

(defun vigil-snapshot-tests--hook (root event session prompt &optional host agent)
  "Hand vigil's snapshot hook EVENT of SESSION and PROMPT, in ROOT, as HOST.
Reported by AGENT, where one is named: Claude Code names none."
  (let ((process-environment
         (append (list (concat "VIGIL_SESSION=" (or host "proj.1"))
                       "GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_SYSTEM=/dev/null")
                 process-environment)))
    (with-temp-buffer
      (insert (json-serialize `((hook_event_name . ,event) (session_id . ,session)
                                (prompt_id . ,prompt) (cwd . ,root)
                                ,@(and agent `((agent . ,agent)))
                                (prompt . "said \"cwd\":\"/elsewhere\""))))
      (should (eq 0 (call-process-region (point-min) (point-max)
                                         vigil-snapshot-tests--program
                                         t t nil "snapshot")))
      ;; What a prompt's hook prints is given to the agent: nothing.
      (should (equal (buffer-string) "")))))

(defun vigil-snapshot-tests--status (root)
  "What git says of ROOT's working tree and index."
  (vigil-git root "status" "--porcelain"))

(defmacro vigil-snapshot-tests--with-turns (&rest body)
  "Run BODY in the fixture's repository after two prompts' worth of work.
The prompt p1 is given; a.py is changed; another session is given a prompt;
new.txt is made; p1's agent stops; c.txt is changed, by nobody's agent; the
prompt p2 is given; b.el is changed, and its agent has not stopped."
  (declare (indent 0))
  `(vigil-codebase-tests--with-repository
     (let ((vigil-snapshot-program vigil-snapshot-tests--program)
           (vigil-snapshot-use-magit nil)
           (before (vigil-snapshot-tests--status root)))
       (ignore before)
       (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p1")
       (vigil-codebase-tests--write root "a.py" "def f():\n    w = 1\n    return w\n")
       (vigil-snapshot-tests--hook root "UserPromptSubmit" "s9" "q1" "other.1" "pi")
       (vigil-codebase-tests--write root "new.txt" "new\n")
       (vigil-snapshot-tests--hook root "Stop" "s1" "p1")
       (vigil-codebase-tests--write root "c.txt" "mine\n")
       (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p2")
       (vigil-codebase-tests--write root "b.el" "(defun b () 3)\n")
       ,@body)))

(ert-deftest vigil-snapshot-keeps-the-repository-as-it-was ()
  "Snapshots are listed oldest first with what they were for, and taking
them changes nothing git says of the working tree."
  (skip-unless (executable-find "git"))
  (vigil-codebase-tests--with-repository
    (let ((before (vigil-snapshot-tests--status root))
          (head (vigil-git root "rev-parse" "HEAD")))
      (should-not (vigil-snapshot-list root))
      (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p1")
      (vigil-snapshot-tests--hook root "Stop" "s1" "p1")
      (should (equal (vigil-snapshot-tests--status root) before))
      (should (equal (vigil-git root "rev-parse" "HEAD") head))
      (let ((snapshots (vigil-snapshot-list root)))
        (should (equal (mapcar (lambda (s) (plist-get s :event)) snapshots)
                       '("UserPromptSubmit" "Stop")))
        (should (equal (plist-get (car snapshots) :session) "s1"))
        (should (equal (plist-get (car snapshots) :prompt) "p1"))
        (should (equal (plist-get (car snapshots) :host) "proj.1"))
        ;; Claude Code does not say who it is: it is the one that does not.
        (should (equal (plist-get (car snapshots) :agent) "claude"))
        ;; Nothing changed in between: the same tree, twice.
        (should (equal (plist-get (car snapshots) :tree)
                       (plist-get (cadr snapshots) :tree)))
        ;; What is not committed is in it: b.el as changed, and d.sh, which
        ;; git does not track.
        (should (string-match-p
                 "d\\.sh"
                 (vigil-git root "ls-tree" "-r" "--name-only"
                                      (plist-get (car snapshots) :commit))))
        (should (equal (vigil-git
                        root "show" (concat (plist-get (car snapshots) :commit) ":b.el"))
                       "(defun b () 2)\n"))))))

(ert-deftest vigil-snapshot-finds-what-changed-after-a-prompt ()
  "A prompt's changes run from its snapshot to its agent's stop, and name
the other agents at work meanwhile; without a stop, to now, or to the next
prompt."
  (skip-unless (executable-find "git"))
  (vigil-snapshot-tests--with-turns
    (should-not (vigil-snapshot-window root "no-such-prompt"))
    ;; p1: stopped.  What came after the stop is not its.
    (let ((window (vigil-snapshot-window root "p1")))
      (should (eq (plist-get window :end) 'stopped))
      (should (equal (vigil-snapshot-changes
                      root (plist-get (plist-get window :from) :commit)
                      (plist-get (plist-get window :to) :commit))
                     '(("M" . "a.py") ("A" . "new.txt"))))
      (should (equal (mapcar (lambda (s) (plist-get s :host)) (plist-get window :others))
                     '("other.1"))))
    ;; p2: not stopped, and nothing after it: until now, one taken to look.
    (should (= (length (vigil-snapshot-list root)) 4))
    (let ((window (vigil-snapshot-window root "p2")))
      (should (eq (plist-get window :end) 'now))
      (should (equal (plist-get (plist-get window :to) :event) "View"))
      (should (equal (vigil-snapshot-changes
                      root (plist-get (plist-get window :from) :commit)
                      (plist-get (plist-get window :to) :commit))
                     '(("M" . "b.el")))))
    (should (= (length (vigil-snapshot-list root)) 5))
    ;; Given another prompt without having stopped: until that prompt.
    (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p3")
    (let ((window (vigil-snapshot-window root "p2")))
      (should (eq (plist-get window :end) 'next-prompt))
      (should (equal (plist-get (plist-get window :to) :prompt) "p3")))))

(ert-deftest vigil-snapshot-says-who-changed-each-file ()
  "A file is one the prompt's edits changed, one a command of it wrote, or
one nothing is known to have changed."
  (skip-unless (executable-find "git"))
  (vigil-snapshot-tests--with-turns
    (let ((history (vigil-history root))
          (now (float-time)))
      (should (equal (vigil-snapshot-cause history "a.py" "p1" (- now 5) now)
                     "1 edit of this prompt"))
      (should (equal (vigil-snapshot-cause history "new.txt" "p1" (- now 5) now)
                     "nothing known to have changed it"))
      (should (equal (vigil-snapshot-cause history "b.el" "p2" (- now 5) now)
                     "a command of this prompt wrote it"))
      ;; An edit for another prompt, made in the window.
      (should (equal (vigil-snapshot-cause history "a.py" "p2" (- now 700) now)
                     "edited meanwhile by proj.1")))))

(ert-deftest vigil-snapshot-shows-the-diff ()
  "Without Magit, the diff is git's, under what it is of and who changed what."
  (skip-unless (executable-find "git"))
  (vigil-snapshot-tests--with-turns
    (let* ((prompt (vigil-history-prompt (vigil-history root) "p1"))
           (buffer (vigil-snapshot-show root prompt)))
      (unwind-protect
          (with-current-buffer buffer
            (should (derived-mode-p 'diff-mode))
            (let ((text (buffer-string)))
              (should (string-match-p
                       "Changed after “rename the variable in f please” (.*, to claude), until its agent stopped at .*At work here meanwhile: other\\.1 (pi)"
                       text))
              (should (string-match-p "^  a\\.py   1 edit of this prompt$" text))
              (should (string-match-p "^  new\\.txt   nothing known to have changed it$" text))
              (should (string-match-p "^\\+    w = 1$" text))
              (should (string-match-p "^\\+new$" text))
              ;; Not what changed after its agent stopped.
              (should-not (string-match-p "mine" text))))
        (kill-buffer buffer)))
    ;; The last prompt given here, asked for by no name.
    (let ((buffer (vigil-snapshot-latest root)))
      (unwind-protect
          (with-current-buffer buffer
            (should (string-match-p "Changed after “now b” (.*, to claude), until now"
                                    (buffer-string)))
            (should (string-match-p "^\\+(defun b () 3)$" (buffer-string))))
        (kill-buffer buffer)))))

(ert-deftest vigil-snapshot-falls-back-to-the-archive ()
  "A prompt no snapshot was kept of shows the lines its edits added, and is
said to be less than a diff."
  (skip-unless (executable-find "git"))
  (vigil-codebase-tests--with-repository
    (let* ((vigil-snapshot-program vigil-snapshot-tests--program)
           (history (vigil-history root))
           (buffer (vigil-snapshot-show root (vigil-history-prompt history "p1"))))
      (unwind-protect
          (with-current-buffer buffer
            (let ((text (buffer-string)))
              (should (string-match-p "No snapshot was kept" text))
              (should (string-match-p "^a\\.py   Edit, .*, 2 out$" text))
              (should (string-match-p "^\\+    z = 1$" text))))
        (kill-buffer buffer))
      (setq buffer (vigil-snapshot-show root (vigil-history-prompt history "p2")))
      (unwind-protect
          (with-current-buffer buffer
            (should (string-match-p "b\\.el  ←  \\$ python3 -" (buffer-string))))
        (kill-buffer buffer))
      ;; And one the archive has nothing of shows nothing.
      (should-not (vigil-snapshot-show root "no-such-prompt"))
      ;; Looking took no snapshot.
      (should-not (vigil-snapshot-list root)))))

(ert-deftest vigil-snapshot-is-asked-for-on-a-prompt ()
  "Wherever a prompt is listed, d on it shows what changed after it."
  (skip-unless (executable-find "git"))
  (vigil-codebase-tests--with-repository
    (let ((prompt (vigil-history-prompt (vigil-history root) "p1"))
          (asked nil))
      (with-temp-buffer
        (setq default-directory root)
        (vigil-codebase-insert-prompt prompt "a note")
        (goto-char (point-min))
        (search-forward "rename")
        (should (eq (lookup-key (get-text-property (point) 'keymap) (kbd "d"))
                    #'vigil-codebase-prompt-changes))
        ;; RET is still the button's.
        (should (eq (lookup-key (get-text-property (point) 'keymap) (kbd "RET"))
                    #'push-button))
        (cl-letf (((symbol-function 'vigil-snapshot-show)
                   (lambda (where what) (setq asked (list where what)))))
          (call-interactively #'vigil-codebase-prompt-changes))
        (should (equal (car asked) root))
        (should (equal (plist-get (cadr asked) :prompt) "p1"))))))

(ert-deftest vigil-snapshot-shows-the-diff-in-magit ()
  "With Magit, the diff is Magit's, between the two snapshots, and says
beside each file who changed it."
  (skip-unless (and (executable-find "git") vigil-snapshot-tests--magit))
  (vigil-snapshot-tests--with-turns
    (let* ((vigil-snapshot-use-magit t)
           (prompt (vigil-history-prompt (vigil-history root) "p1"))
           (buffer (vigil-snapshot-show root prompt)))
      (unwind-protect
          (with-current-buffer buffer
            (should (derived-mode-p 'magit-diff-mode))
            (should (string-match-p "Changed after “rename the variable in f please”"
                                    (format "%s" header-line-format)))
            (should (string-match-p "w = 1" (buffer-string)))
            (let ((said (mapcar (lambda (overlay) (overlay-get overlay 'after-string))
                                (cl-remove-if-not
                                 (lambda (overlay) (overlay-get overlay 'vigil-magit-range))
                                 (overlays-in (point-min) (point-max))))))
              ;; Each file where Magit names it: in the diff, and in the
              ;; summary over it where there is one.
              (should (>= (length said) 2))
              (should (cl-some (lambda (s) (string-match-p "nothing known" s)) said))
              (should (cl-some (lambda (s) (string-match-p "1 edit of this prompt" s)) said)))
            ;; Shown another range, it says no more of this one.
            (if (boundp 'magit-buffer-diff-range)
                (setq magit-buffer-diff-range "HEAD~1..HEAD")
              (setq magit-buffer-range "HEAD~1..HEAD"))
            (vigil-magit--annotate-range)
            (should-not vigil-magit--range)
            (should-not (cl-some (lambda (overlay) (overlay-get overlay 'vigil-magit-range))
                                 (overlays-in (point-min) (point-max)))))
        (kill-buffer buffer)))))

(defun vigil-snapshot-tests--files-shown ()
  "The files whose diff this buffer has, in the order it has them."
  (let (found)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward "^diff --git a/\\(.*\\) b/" nil t)
        (push (match-string-no-properties 1) found)))
    (nreverse found)))

(ert-deftest vigil-snapshot-takes-a-message-sent-meanwhile-as-the-prompts-own ()
  "A message sent while the agent works has a snapshot under the prompt's
own id: the prompt is listed once, and its changes run on past it."
  (skip-unless (executable-find "git"))
  (vigil-codebase-tests--with-repository
    (let ((vigil-snapshot-program vigil-snapshot-tests--program))
      (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p1")
      (vigil-codebase-tests--write root "a.py" "one\n")
      (vigil-snapshot-tests--hook root "Stop" "s1" "p1")
      (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p1")
      (vigil-codebase-tests--write root "new.txt" "new\n")
      (vigil-snapshot-tests--hook root "Stop" "s1" "p1")
      (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p2")
      (should (equal (mapcar (lambda (step) (plist-get step :prompt))
                             (vigil-snapshot-steps root))
                     '("p1" "p2")))
      (let ((window (vigil-snapshot-window root "p1")))
        (should (eq (plist-get window :end) 'stopped))
        (should (equal (vigil-snapshot-changes
                        root (plist-get (plist-get window :from) :commit)
                        (plist-get (plist-get window :to) :commit))
                       '(("M" . "a.py") ("A" . "new.txt")))))
      ;; Asked for what is kept, nothing is taken to look.
      (let ((kept (length (vigil-snapshot-list root))))
        (should-not (plist-get (vigil-snapshot-window root "p2" nil t) :to))
        (should (= (length (vigil-snapshot-list root)) kept))))))

(ert-deftest vigil-snapshot-steps-from-prompt-to-prompt ()
  "What changed after a prompt is one of its session's prompts: the next and
the one before are a key away, and those that changed nothing are passed
over."
  (skip-unless (executable-find "git"))
  (vigil-snapshot-tests--with-turns
    ;; The session's own prompts, not the other's.
    (should (equal (mapcar (lambda (step) (plist-get step :prompt))
                           (vigil-snapshot-steps root))
                   '("p1" "q1" "p2")))
    (should (equal (mapcar (lambda (step) (plist-get step :prompt))
                           (vigil-snapshot-steps root "proj.1"))
                   '("p1" "p2")))
    ;; A prompt after which nothing changed, and one after which b.el did.
    (vigil-snapshot-tests--hook root "Stop" "s1" "p2")
    (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p3")
    (vigil-snapshot-tests--hook root "Stop" "s1" "p3")
    (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p4")
    (vigil-codebase-tests--write root "b.el" "(defun b () 4)\n")
    (vigil-snapshot-tests--hook root "Stop" "s1" "p4")
    (let ((buffer (vigil-snapshot-show root "p1")))
      (unwind-protect
          (with-current-buffer buffer
            (should vigil-snapshot-step-mode)
            (should (string-match-p "\\`1/4  Changed after “rename the variable"
                                    (buffer-string)))
            (should (eq (key-binding (kbd "]")) #'vigil-snapshot-next))
            (should (eq (key-binding (kbd "[")) #'vigil-snapshot-previous))
            (vigil-snapshot-next)
            (should (eq (current-buffer) buffer))
            (should (string-match-p "\\`2/4  Changed after “now b”" (buffer-string)))
            (should (equal (vigil-snapshot-tests--files-shown) '("b.el")))
            ;; p3 changed nothing.
            (vigil-snapshot-next)
            (should (string-match-p "\\`4/4  Changed after prompt p4" (buffer-string)))
            (should (string-match-p "^\\+(defun b () 4)$" (buffer-string)))
            (should-error (vigil-snapshot-next) :type 'user-error)
            (should (string-match-p "\\`4/4 " (buffer-string)))
            (vigil-snapshot-previous)
            (should (string-match-p "\\`2/4 " (buffer-string)))
            (vigil-snapshot-previous)
            (should (string-match-p "\\`1/4 " (buffer-string)))
            (should-error (vigil-snapshot-previous) :type 'user-error))
        (kill-buffer buffer)))))

(ert-deftest vigil-snapshot-narrows-and-orders-the-files ()
  "A prompt's changes are narrowed to a kind of file, or to what the prompt
is known to have written; put in another order; and stay so from prompt
to prompt."
  (skip-unless (executable-find "git"))
  (vigil-snapshot-tests--with-turns
    (vigil-snapshot-tests--hook root "Stop" "s1" "p2")
    (vigil-snapshot-tests--hook root "UserPromptSubmit" "s1" "p3")
    (vigil-codebase-tests--write root "aa.md" "one\n")
    (make-directory (expand-file-name "tests" root))
    (vigil-codebase-tests--write root "tests/t.py" "1\n2\n3\n4\n5\n6\n7\n")
    (vigil-codebase-tests--write root "zz.py" "1\n2\n3\n")
    (vigil-snapshot-tests--hook root "Stop" "s1" "p3")
    (should (equal (mapcar #'vigil-snapshot-file-kind
                           '("zz.py" "tests/t.py" "aa.md" "a_test.go" "docs/x.py"))
                   '(code tests docs tests docs)))
    (let ((buffer (vigil-snapshot-show root "p3")))
      (unwind-protect
          (with-current-buffer buffer
            (should (equal (vigil-snapshot-tests--files-shown)
                           '("aa.md" "tests/t.py" "zz.py")))
            (vigil-snapshot-order-by 'kind)
            (should (equal (vigil-snapshot-tests--files-shown)
                           '("zz.py" "tests/t.py" "aa.md")))
            (should (string-match-p
                     "In order: code, then tests, then documentation$"
                     (buffer-substring (point-min) (line-end-position))))
            (vigil-snapshot-order-by 'lines)
            (should (equal (vigil-snapshot-tests--files-shown)
                           '("tests/t.py" "zz.py" "aa.md")))
            (vigil-snapshot-narrow 'tests)
            (should (equal (vigil-snapshot-tests--files-shown) '("tests/t.py")))
            (should (string-match-p "Only tests: 1 of 3 files"
                                    (buffer-substring (point-min) (line-end-position))))
            ;; No earlier prompt changed a test: this one stays.
            (should-error (vigil-snapshot-previous) :type 'user-error)
            (should (equal (vigil-snapshot-tests--files-shown) '("tests/t.py")))
            ;; Documentation, and it stays so on the way back: p2 changed
            ;; none, p1 made new.txt.
            (vigil-snapshot-narrow 'docs)
            (should (equal (vigil-snapshot-tests--files-shown) '("aa.md")))
            (vigil-snapshot-previous)
            (should (string-match-p "\\`1/3 " (buffer-string)))
            (should (equal (vigil-snapshot-tests--files-shown) '("new.txt")))
            ;; What the prompt is known to have written, and the rest.
            (vigil-snapshot-narrow 'own)
            (should (equal (vigil-snapshot-tests--files-shown) '("a.py")))
            (vigil-snapshot-narrow 'others)
            (should (equal (vigil-snapshot-tests--files-shown) '("new.txt")))
            ;; Nothing of a kind: said, and what is shown stays.
            (should-error (vigil-snapshot-narrow 'tests) :type 'user-error)
            (should (equal (vigil-snapshot-tests--files-shown) '("new.txt")))
            (vigil-snapshot-narrow nil)
            (should (equal (vigil-snapshot-tests--files-shown) '("a.py" "new.txt")))
            (should-not (string-match-p "Only"
                                        (buffer-substring (point-min)
                                                          (line-end-position)))))
        (kill-buffer buffer)))))

(ert-deftest vigil-snapshot-lists-the-prompts-as-a-log ()
  "The prompts of a repository are listed with what changed after each, the
newest first; one opens to its changes, among those listed."
  (skip-unless (executable-find "git"))
  (vigil-snapshot-tests--with-turns
    (vigil-snapshot-tests--hook root "Stop" "s1" "p2")
    (let ((kept (length (vigil-snapshot-list root)))
          (log (vigil-snapshot-log root))
          (visited nil)
          shown)
      (unwind-protect
          (with-current-buffer log
            (should (derived-mode-p 'vigil-snapshot-log-mode))
            ;; Listing them took no snapshot.
            (should (= (length (vigil-snapshot-list root)) kept))
            (should (equal (mapcar (lambda (entry)
                                     (mapcar #'substring-no-properties
                                             (cdr (append (cadr entry) nil))))
                                   tabulated-list-entries)
                           '(("proj.1" "1" "+1" "-1" "now b")
                             ;; The other session's agent has not stopped.
                             ("other.1" "…" "…" "…" "prompt q1")
                             ("proj.1" "2" "+3" "-6" "rename the variable in f please"))))
            ;; The most changed first.
            (should (funcall (vigil-base-by-number 3)
                             (nth 2 tabulated-list-entries)
                             (nth 0 tabulated-list-entries)))
            ;; One session's.
            (vigil-snapshot-log-narrow "proj.1")
            (should (= (length tabulated-list-entries) 2))
            (goto-char (point-min))
            (should (eql (tabulated-list-get-id) 1))
            ;; Its prompt, in its session's buffer.
            (cl-letf (((symbol-function 'vigil-status-goto-prompt)
                       (lambda (session time) (setq visited (list session time)))))
              (provide 'vigil-status)
              (vigil-snapshot-log-visit-prompt))
            (should (equal (car visited) "proj.1"))
            (should (numberp (cadr visited)))
            (setq shown (vigil-snapshot-log-show))
            (with-current-buffer shown
              (should (string-match-p "\\`2/2  Changed after “now b”" (buffer-string)))
              (vigil-snapshot-previous)
              (should (string-match-p "\\`1/2 " (buffer-string)))
              ;; And back to the list, at the prompt shown.
              (vigil-snapshot-log-here)
              (should (eq (current-buffer) log))
              (should (eql (tabulated-list-get-id) 0))))
        (when (buffer-live-p shown) (kill-buffer shown))
        (kill-buffer log)))))

(ert-deftest vigil-snapshot-steps-narrows-and-orders-in-magit ()
  "In Magit the same keys step, narrow and order, and are gone with the
range."
  (skip-unless (and (executable-find "git") vigil-snapshot-tests--magit))
  (vigil-snapshot-tests--with-turns
    (vigil-snapshot-tests--hook root "Stop" "s1" "p2")
    (let* ((vigil-snapshot-use-magit t)
           (buffer (vigil-snapshot-show root "p1"))
           (files (lambda ()
                    (mapcar (lambda (section) (oref section value))
                            (vigil-magit--sections magit-root-section 'file)))))
      (unwind-protect
          (with-current-buffer buffer
            (should (derived-mode-p 'magit-diff-mode))
            (should vigil-snapshot-step-mode)
            (should (string-match-p "\\` 1/2  Changed after" header-line-format))
            (should (eq (key-binding (kbd "]")) #'vigil-snapshot-next))
            (should (eq (key-binding (kbd ";")) #'vigil-magit-inspect-call))
            (should (equal (delete-dups (funcall files)) '("a.py" "new.txt")))
            (vigil-snapshot-order-by 'lines)
            (should (eq (current-buffer) buffer))
            (should vigil-snapshot-step-mode)
            (should (cl-some (lambda (arg) (string-prefix-p "-O" arg))
                             magit-buffer-diff-args))
            (vigil-snapshot-narrow 'docs)
            (should (equal (delete-dups (funcall files)) '("new.txt")))
            (should (string-match-p "Only documentation: 1 of 2 files"
                                    header-line-format))
            (vigil-snapshot-narrow nil)
            (vigil-snapshot-next)
            (should (eq (current-buffer) buffer))
            (should (string-match-p "\\` 2/2  Changed after “now b”" header-line-format))
            (should (equal (delete-dups (funcall files)) '("b.el")))
            ;; One order asked for, and no more than one.
            (should (= 1 (cl-count-if (lambda (arg) (string-prefix-p "-O" arg))
                                      magit-buffer-diff-args)))
            ;; Shown another range, the keys and the order are gone.
            (if (boundp 'magit-buffer-diff-range)
                (setq magit-buffer-diff-range "HEAD~1..HEAD")
              (setq magit-buffer-range "HEAD~1..HEAD"))
            (vigil-magit--annotate-range)
            (should-not vigil-snapshot-step-mode)
            (should-not vigil-snapshot--shown)
            (should-not (cl-some (lambda (arg) (string-prefix-p "-O" arg))
                                 magit-buffer-diff-args)))
        (kill-buffer buffer)))))

(provide 'vigil-snapshot-tests)
;;; vigil-snapshot-tests.el ends here
