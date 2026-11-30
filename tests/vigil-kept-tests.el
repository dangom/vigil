;;; vigil-kept-tests.el --- The files a command named, as they were -*- lexical-binding: t; -*-

;; Reports written the way `vigil hook' writes them once it has kept the
;; files a command named, and the files kept as it keeps them, in a
;; directory of the test's own.  Needs nothing of cooked's.
;;
;;   emacs -Q --batch -L emacs -l tests/vigil-kept-tests.el \
;;         -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'vigil)

(defvar vigil-kept-tests--n 0)

(defun vigil-kept-tests--keep (text)
  "Keep TEXT as the hook keeps a file, and give what it says of it."
  (let* ((sha (secure-hash 'sha256 text))
         (file (expand-file-name (concat (substring sha 0 2) "/" sha) vigil-kept-directory)))
    (make-directory (file-name-directory file) t)
    (let ((coding-system-for-write 'utf-8)) (write-region text nil file nil 'silent))
    `((sha . ,sha) (bytes . ,(string-bytes text)) (mtime . 1700000000.0))))

(defun vigil-kept-tests--report (event id command files &optional response)
  "Write the report EVENT of the command ID, COMMAND, that named FILES."
  (let ((directory (expand-file-name "kept.1" vigil-directory)))
    (make-directory directory t)
    (with-temp-file (expand-file-name
                     (format "1700000000.%06d-1-1.json" (cl-incf vigil-kept-tests--n))
                     directory)
      (insert (json-serialize
               `((hook_event_name . ,event) (tool_name . "Bash") (tool_use_id . ,id)
                 (cwd . "/tmp/proj") (tool_input . ((command . ,command)))
                 ,@(and response `((tool_response . ,response)))
                 (vigil_files . ,(vconcat files))))))))

(defmacro vigil-kept-tests--with (&rest body)
  "Run BODY with records and kept files in directories of the test's own.
`scratch' is a directory that stands for /tmp."
  (declare (indent 0))
  `(let* ((top (make-temp-file "vigil-kept" t))
          (vigil-directory (expand-file-name "records" top))
          (vigil-kept-directory (expand-file-name "files" top))
          (scratch (file-name-as-directory (expand-file-name "scratch" top))))
     (make-directory scratch t)
     (unwind-protect (progn ,@body)
       (dolist (buffer (buffer-list))
         (when (string-prefix-p "*vigil" (buffer-name buffer))
           (with-current-buffer buffer (when (bound-and-true-p vigil-mode) (vigil--stop)))
           (kill-buffer buffer)))
       (delete-directory top t))))

(defun vigil-kept-tests--body (id)
  "What is shown of the call ID of the session \"kept.1\", as text."
  (let* ((agent (vigil-agent-buffer "kept.1"))
         (call (gethash id (buffer-local-value 'vigil--calls agent))))
    (should call)
    (with-temp-buffer
      (vigil--insert-body call)
      (buffer-string))))

(ert-deftest vigil-kept-shows-a-file-as-the-command-found-it-and-left-it ()
  "Under a command: the script it named as it was when the command began,
what the command changed in it, and what it wrote that was not there before."
  (vigil-kept-tests--with
    (let* ((script (concat scratch "drive.el"))
           (out (concat scratch "page.out"))
           (gone (concat scratch "gone.txt"))
           (command (format "sed -i '' s/a/b/ %s; emacs --batch -l %s > %s; rm %s"
                            script script out gone))
           (before "(message \"a\")\n(run-the-tests)\n")
           (after "(message \"b\")\n(run-the-tests)\n"))
      (vigil-kept-tests--report
       "PreToolUse" "c1" command
       `(((path . ,script) ,@(vigil-kept-tests--keep before))
         ((path . ,out))
         ((path . ,gone) ,@(vigil-kept-tests--keep "bye\n"))
         ((path . ,(concat scratch "big.bin")) (bytes . 9000000) (mtime . 1.0))))
      (vigil-kept-tests--report
       "PostToolUse" "c1" command
       `(((path . ,script) ,@(vigil-kept-tests--keep after))
         ((path . ,out) ,@(vigil-kept-tests--keep "PASS 1\nPASS 2\nEND\n"))
         ((path . ,gone))
         ((path . ,(concat scratch "big.bin")) (bytes . 9000000) (mtime . 1.0)))
       '((stdout . "")))
      (let ((text (vigil-kept-tests--body "c1")))
        (should (string-match-p "^Files\n\n" text))
        ;; The script, as it was; highlighted as what it is.
        (should (string-match-p
                 "drive\\.el  before · [0-9]+\n(message \"a\")\n(run-the-tests)\n"
                 text))
        (let ((at (string-match "run-the-tests" text)))
          (should (get-text-property (string-match "\"a\"" text) 'face text))
          (ignore at))
        ;; What the command changed in it.
        (should (string-match-p
                 "drive\\.el  changed\n@@[^\n]*@@\n-(message \"a\")\n\\+(message \"b\")\n"
                 text))
        ;; What it wrote, which was not there.
        (should (string-match-p "page\\.out  before · not there\n" text))
        (should (string-match-p
                 "page\\.out  after · [0-9]+\nPASS 1\nPASS 2\nEND\n"
                 text))
        ;; What it removed, and what was not kept.
        (should (string-match-p "gone\\.txt  before · [0-9]+\nbye\n" text))
        (should (string-match-p "gone\\.txt  after · removed\n" text))
        (should (string-match-p "big\\.bin  before · 8\\.6M · not kept" text))
        ;; A script shown as it was kept is not shown again as it is now.
        (should (equal (vigil-kept-shown
                        (gethash "c1" (buffer-local-value 'vigil--calls
                                                          (vigil-agent-buffer "kept.1"))))
                       (list script out gone)))))))

(ert-deftest vigil-kept-shows-what-a-running-command-has-written-so-far ()
  "While a command runs, a file it named that has changed since it began is
shown as it is now: its last lines.  Once it has ended, as it was kept."
  (vigil-kept-tests--with
    (let* ((out (concat scratch "page.out"))
           (command (format "run-tests > %s" out))
           (vigil-kept-now-lines 2))
      (vigil-kept-tests--report "PreToolUse" "c1" command `(((path . ,out))))
      (write-region "PASS 1\nPASS 2\nPASS 3\n" nil out nil 'silent)
      (let ((text (vigil-kept-tests--body "c1")))
        (should (string-match-p "page\\.out  before · not there\n" text))
        (should (string-match-p
                 "page\\.out  now · [0-9]+ · [0-9]+s ago\n… 1 lines above\nPASS 2\nPASS 3\n"
                 text)))
      ;; A file that has not changed since is not shown twice.
      (vigil-kept-tests--report
       "PreToolUse" "c2" command
       `(((path . ,out) (mtime . ,(+ 10 (float-time)))
          ,@(vigil-kept-tests--keep "PASS 1\nPASS 2\nPASS 3\n"))))
      (with-current-buffer (vigil-agent-buffer "kept.1") (vigil--scan (current-buffer)))
      (should-not (string-match-p "  now · " (vigil-kept-tests--body "c2"))))))

(ert-deftest vigil-kept-says-which-call-wrote-a-file ()
  "Under a file a command named is the call that last wrote it before: a tool
that writes files, or a command that sent what it printed there."
  (vigil-kept-tests--with
    (let* ((script (concat scratch "drive.el"))
           (list (concat scratch "names.txt"))
           (write (lambda (id tool input)
                    (let ((directory (expand-file-name "kept.1" vigil-directory)))
                      (make-directory directory t)
                      (with-temp-file (expand-file-name
                                       (format "1700000000.%06d-1-1.json"
                                               (cl-incf vigil-kept-tests--n))
                                       directory)
                        (insert (json-serialize
                                 `((hook_event_name . "PostToolUse") (tool_name . ,tool)
                                   (tool_use_id . ,id) (cwd . "/tmp/proj")
                                   (tool_input . ,input)
                                   (tool_response . ((ok . t)))))))))))
      (funcall write "w0" "Write" `((file_path . ,script) (content . "(first)\n")))
      (funcall write "w1" "Write" `((file_path . ,script) (content . "(second)\n")))
      (funcall write "w2" "Bash" `((command . ,(format "ls src | sort > %s" list))))
      (funcall write "w3" "Bash" `((command . ,(format "cat %s" list))))
      (vigil-kept-tests--report
       "PostToolUse" "c1" (format "emacs --batch -l %s < %s" script list)
       nil '((stdout . "")))
      (vigil-kept-tests--report
       "PreToolUse" "c1" (format "emacs --batch -l %s < %s" script list)
       `(((path . ,script) ,@(vigil-kept-tests--keep "(second)\n"))
         ((path . ,list) ,@(vigil-kept-tests--keep "a\nb\n"))))
      (funcall write "w4" "Write" `((file_path . ,script) (content . "(after)\n")))
      (let* ((agent (vigil-agent-buffer "kept.1"))
             (calls (buffer-local-value 'vigil--calls agent))
             (call (gethash "c1" calls)))
        ;; The last before it, not one after; and a command that only read
        ;; it is not one that wrote it.
        (let ((vigil--rendering-agent agent))
          (should (eq (vigil-kept--writer script call) (gethash "w1" calls)))
          (should (eq (vigil-kept--writer list call) (gethash "w2" calls)))
          (should-not (vigil-kept--writer (concat scratch "other") call))
          (let ((text (with-temp-buffer (vigil--insert-body call) (buffer-string))))
            (should (string-match-p
                     "drive\\.el  before · [0-9]+\n  written by Write  [^\n]*drive\\.el"
                     text))
            (should (string-match-p "names\\.txt  [^\n]+\n  written by Bash  ls src | sort > " text))))
        ;; Drawn of no agent, it says nothing of that.
        (should-not (string-match-p "written by"
                                    (with-temp-buffer (vigil--insert-body call)
                                                      (buffer-string))))
        ;; The ways a command writes a file.
        (cl-flet ((writes (command)
                    (vigil-kept--writes-p
                     (vigil-call--make :name "Bash" :input `((command . ,command)))
                     "/tmp/x.sh")))
          (should (writes "cat > /tmp/x.sh <<'EOF'\necho\nEOF"))
          (should (writes "echo hi >>/tmp/x.sh"))
          (should (writes "make | tee -a /tmp/x.sh"))
          (should (writes "cp a.sh /tmp/x.sh && chmod +x /tmp/x.sh"))
          (should (writes "sed -i '' s/a/b/ /tmp/x.sh"))
          (should-not (writes "cat /tmp/x.sh"))
          (should-not (writes "cp /tmp/x.sh b.sh"))
          (should-not (writes "echo hi > /tmp/x.sh.bak")))))))

(ert-deftest vigil-kept-says-nothing-of-a-command-that-named-none ()
  "A call whose reports name no file has no such section; nor a file whose
kept copy is gone, more than that it was there."
  (vigil-kept-tests--with
    (let ((directory (expand-file-name "kept.1" vigil-directory)))
      (make-directory directory t)
      (with-temp-file (expand-file-name "1700000000.000001-1-1.json" directory)
        (insert (json-serialize
                 '((hook_event_name . "PostToolUse") (tool_name . "Bash")
                   (tool_use_id . "c1") (tool_input . ((command . "make test")))
                   (tool_response . ((stdout . "ok"))))))))
    (should-not (string-match-p "^Files$" (vigil-kept-tests--body "c1")))
    (should-not (vigil-kept--file '((sha . "../../etc/passwd"))))
    (should-not (vigil-kept--file '((sha . "0123456789abcdef0123"))))))

(provide 'vigil-kept-tests)
;;; vigil-kept-tests.el ends here
