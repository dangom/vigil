;;; vigil-command-tests.el --- A shell command, untangled and explained -*- lexical-binding: t; -*-

;; Laying a command out takes shfmt, and laying its Python out takes ruff;
;; the tests that need them are skipped without them.  The manuals are
;; canned text: nothing here depends on what `man' has on this machine.
;;
;;   emacs -Q --batch -L ../cooked/lisp -L emacs -l tests/vigil-command-tests.el \
;;         -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'vigil)
(require 'vigil-command)

(defmacro vigil-command-tests--fresh (&rest body)
  "Run BODY with nothing remembered of commands or manuals."
  `(let ((vigil-command--tidied (make-hash-table :test #'equal))
         (vigil-command--manuals (make-hash-table :test #'equal)))
     ,@body))

(defun vigil-command-tests--shell (command)
  "COMMAND laid out, as plain text."
  (substring-no-properties (plist-get (vigil-command-tidy command) :shell)))

(defun vigil-command-tests--blocks (command)
  "The programs taken out of COMMAND, as (LABEL . CODE) in plain text."
  (mapcar (lambda (block) (cons (substring-no-properties (car block))
                                (substring-no-properties (cdr block))))
          (plist-get (vigil-command-tidy command) :blocks)))

(ert-deftest vigil-command-breaks-long-chains-only ()
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   (should (equal (vigil-command-tests--shell "cd x && ls | wc -l") "cd x && ls | wc -l"))
   (should (equal (vigil-command-tests--shell
                   "git log --oneline -20 | grep -v Merge | awk '{print $1}' | xargs -n1 git show --stat | head")
                  (concat "git log --oneline -20 \\\n  | grep -v Merge \\\n"
                          "  | awk '{print $1}' \\\n  | xargs -n1 git show --stat \\\n"
                          "  | head")))
   ;; One statement a line.
   (should (equal (vigil-command-tests--shell "a; b") "a\nb"))))

(ert-deftest vigil-command-takes-out-python ()
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   (let ((command "python3 -c \"import os; print(\\\"hi\\\", os.sep)\" 2>&1"))
     (should (equal (vigil-command-tests--shell command) "python3 -c ‹1› 2>&1"))
     (pcase-let ((`((,label . ,code)) (vigil-command-tests--blocks command)))
       (should (equal label "‹1› python3 -c"))
       ;; The shell's quoting is undone: this is what Python was given.
       (should (string-match-p "print(\"hi\", os.sep)" code))
       (when (executable-find "ruff")
         (should (equal code "import os\n\nprint(\"hi\", os.sep)")))))
   ;; Past a wrapper, and the placeholder face where the program was.
   (let ((tidy (vigil-command-tidy "timeout 60 uv run python -c 'x = 1'")))
     (should (equal (substring-no-properties (plist-get tidy :shell))
                    "timeout 60 uv run python -c ‹1›"))
     (should (eq (get-text-property (string-match "‹" (plist-get tidy :shell))
                                    'face (plist-get tidy :shell))
                 'vigil-command-placeholder)))))

(ert-deftest vigil-command-takes-out-osascript-by-language ()
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   (let ((command "cd /tmp && timeout 60 osascript -l JavaScript -e 'const N = Application(\"Notes\"); JSON.stringify({n: 1})' 2>&1"))
     (should (equal (vigil-command-tests--shell command)
                    "cd /tmp && timeout 60 osascript -l JavaScript -e ‹1› 2>&1"))
     (pcase-let ((`((,label . ,code)) (vigil-command-tests--blocks command)))
       (should (equal label "‹1› osascript -e"))
       ;; Highlighted as JavaScript.
       (should (eq (get-text-property
                    0 'face (cdar (plist-get (vigil-command-tidy command) :blocks)))
                   'font-lock-keyword-face))
       (when (executable-find "prettier")
         (should (equal (substring-no-properties code)
                        "const N = Application(\"Notes\");\nJSON.stringify({ n: 1 });")))))
   ;; The language named, attached or apart, in any case; else AppleScript.
   (cl-flet ((mode (words)
               (let ((args (mapcar (lambda (word) (cons nil word)) words)))
                 (vigil-command--interpreter-mode (vigil-command--interpreter args) args))))
     (should (eq (mode '("osascript" "-l" "JavaScript" "-e" "1")) 'js-mode))
     (should (eq (mode '("osascript" "-ljavascript" "-e" "1")) 'js-mode))
     (should (eq (mode '("osascript" "-e" "1")) 'applescript-mode))
     (should (eq (mode '("python3" "-c" "1")) 'python-mode)))
   ;; From its standard input.
   (pcase-let ((`((,label . ,_))
                (vigil-command-tests--blocks
                 "osascript -l JavaScript <<'EOF'\nApplication('Notes').name()\nEOF")))
     (should (equal label "‹1› osascript, from its standard input")))))

(ert-deftest vigil-command-takes-out-perl ()
  "A Perl program is taken out wherever its option ends a cluster of letters,
and highlighted inside its regular expressions, not as one string each."
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   (let ((command "perl -0777 -i -pe 's/foo(\\d+)/bar$1/g' emacs/*.el && git diff --stat"))
     (should (string-match-p "\\`perl -0777 -i -pe ‹1› emacs/\\*\\.el"
                             (vigil-command-tests--shell command)))
     (pcase-let ((`((,label . ,_)) (vigil-command-tests--blocks command)))
       (should (equal label "‹1› perl -pe")))
     (let* ((code (cdar (plist-get (vigil-command-tidy command) :blocks)))
            (face (lambda (text)
                    (get-text-property (string-match (regexp-quote text) code) 'face code))))
       ;; What is matched is a string; the group around it is not.
       (should (eq (funcall face "foo") 'font-lock-string-face))
       (should-not (eq (funcall face "(") 'font-lock-string-face))
       (should (funcall face "("))))
   ;; `-E', and a heredoc on its standard input.
   (pcase-let ((`((,label . ,_))
                (vigil-command-tests--blocks "perl -MJSON::PP -E 'say 1' < x.json")))
     (should (equal label "‹1› perl -E")))
   (pcase-let ((`((,label . ,code))
                (vigil-command-tests--blocks
                 "perl - <<'EOF'\nmy @a=(1,2);foreach my $x (@a){print $x*2,\"\\n\";}\nEOF")))
     (should (equal label "‹1› perl, from its standard input"))
     ;; Laid out, where perltidy is here: a statement a line.
     (when (executable-find "perltidy")
       (should (string-match-p "\\`my @a = ( 1, 2 );\nforeach my \\$x (@a) {\n"
                               (substring-no-properties code)))))
   ;; A program that is nothing but substitutions: what is replaced and
   ;; what replaces it, each as it reads in the file.
   (let ((command (concat "perl -0pi -e 's/Home counts what waits there\\n  only while "
                          "something does\\./Home says so (`r` \"refile\"),\\n  and counts "
                          "only while something is there./; s|a/b|c|g' CHANGELOG.md")))
     (pcase-let ((`((,_ . ,code)) (vigil-command-tests--blocks command)))
       (should (equal (substring-no-properties code)
                      (concat "s/\n"
                              "Home counts what waits there\\n\n"
                              "  only while something does\\.\n"
                              "/\n"
                              "Home says so (`r` \"refile\"),\\n\n"
                              "  and counts only while something is there.\n"
                              "/;\n"
                              "s|a/b|c|g")))))
   ;; Brackets, a delimiter escaped, and what is short left on its line.
   (should (equal (vigil-command-format-perl "s{x{1,2}} {y}gx; s/a\\/b/\\n/")
                  "s{x{1,2}} {y}gx;\ns/a\\/b/\\n/"))
   ;; Anything else in it, and it is a program: perltidy's, or as given.
   (should-not (vigil-command--perl-substitutions "print if /foo/; s/a/b/"))
   (should-not (vigil-command--perl-substitutions "s/a/b/ if $x"))
   ;; A Perl file is the same mode's, whatever Emacs would visit it in.
   (should (eq (vigil-command--mode-for-file "x.pl") 'cperl-mode))))

(ert-deftest vigil-command-takes-out-emacs-lisp ()
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   ;; Each --eval is a program, highlighted as Emacs Lisp.
   (let ((command "emacs -Q --batch -L emacs --eval \"(defun f () (message \\\"hi\\\"))\" --eval '(f)' 2>&1"))
     (should (equal (vigil-command-tests--shell command)
                    "emacs -Q --batch -L emacs --eval ‹1› --eval ‹2› 2>&1"))
     (pcase-let ((`((,label . ,code) (,_ . ,second)) (vigil-command-tests--blocks command)))
       (should (equal label "‹1› emacs --eval"))
       ;; The shell's quoting is undone: this is what Emacs was given.
       (should (string-match-p "(message \"hi\"))\\'" code))
       (should (equal second "(f)")))
     (let ((code (cdar (plist-get (vigil-command-tidy command) :blocks))))
       (should (eq (get-text-property (string-match "defun" code) 'face code)
                   'font-lock-keyword-face))))
   ;; emacsclient, by either name of the option.
   (dolist (option '("-e" "--eval"))
     (pcase-let ((`((,label . ,code))
                  (vigil-command-tests--blocks
                   (format "emacsclient %s '(buffer-name)'" option))))
       (should (equal label (format "‹1› emacsclient %s" option)))
       (should (equal code "(buffer-name)"))))
   ;; Laid out by Emacs: a number stays a number.
   (when (fboundp 'pp-emacs-lisp-code)
     (should (equal (cdar (vigil-command-tests--blocks
                           "emacs --batch --eval '(let ((width 80) (name \"a;b?\")) (dolist (b (buffer-list)) (when (buffer-file-name b) (with-current-buffer b (save-buffer)))) (message \"%s %s\" width name))'"))
                    "(let ((width 80)
      (name \"a;b?\"))
  (dolist (b (buffer-list))
    (when (buffer-file-name b)
      (with-current-buffer b
        (save-buffer))))
  (message \"%s %s\" width name))"))
     ;; As given where printing would lose something, or it does not read.
     (dolist (code '("(progn (f)   (g)) ; why" "(insert   ?a)" "(progn   (f"))
       (should (equal (vigil-command-format-elisp code) nil))
       (should (equal (cdar (vigil-command-tests--blocks
                             (format "emacs --batch --eval '%s'" code)))
                      code))))
   ;; A long option is not a cluster of letters ending in e.
   (should-not (vigil-command-tests--blocks "emacs --batch -l tests/file.el -f run"))))

(ert-deftest vigil-command-heredocs-run-or-written ()
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   (let ((command (concat "cat > app.py <<'EOF'\nx=1;y=2\nEOF\n"
                          "python3 - <<'PY'\nimport os;print(os.getcwd())\nPY")))
     (should (equal (vigil-command-tests--shell command)
                    "cat > app.py << 'EOF'\n‹1›\nEOF\npython3 - << 'PY'\n‹2›\nPY"))
     (let ((blocks (vigil-command-tests--blocks command)))
       ;; Written to a file: laid out too, when its formatter is there.
       (should (equal (car (nth 0 blocks)) "‹1› written to app.py"))
       (should (equal (cdr (nth 0 blocks))
                      (if (executable-find "ruff") "x = 1\ny = 2" "x=1;y=2")))
       (should (equal (car (nth 1 blocks)) "‹2› python3, from its standard input"))
       (when (executable-find "ruff")
         (should (equal (cdr (nth 1 blocks)) "import os\n\nprint(os.getcwd())")))))))

(ert-deftest vigil-command-never-runs-what-it-reads ()
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   (let* ((dir (make-temp-file "vigil-command" t))
          (marker (expand-file-name "ran" dir))
          (command (format "echo $(touch %s) && python3 -c 'open(%S, \"w\")'"
                           marker marker)))
     (unwind-protect
         (progn
           (should (vigil-command-tidy command))
           (cl-letf (((symbol-function 'vigil-command--manual) #'ignore))
             (should (vigil-command-explain command)))
           (should-not (file-exists-p marker)))
       (delete-directory dir t)))))

(ert-deftest vigil-command-not-shell-is-shown-as-given ()
  (vigil-command-tests--fresh
   (let ((vigil-command-shfmt "vigil-no-such-program"))
     (should-not (vigil-command-tidy "ls | wc")))
   (when (executable-find vigil-command-shfmt)
     (should-not (vigil-command-tidy "if then (( fi")))
   (with-temp-buffer
     (vigil--render (vigil-call--make :name "Bash" :input '((command . "if then (( fi"))
                                      :response '((stdout . ""))))
     (should (string-prefix-p "$ if then (( fi\n" (buffer-string))))))

(ert-deftest vigil-command-on-one-line ()
  "To be listed: one line, read as the shell would read it."
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   (let ((line (lambda (command) (substring-no-properties (vigil-command-line command)))))
     (should (equal (funcall line "a; b") "a; b"))
     (should (equal (funcall line "git log --oneline -20 | grep -v Merge | awk '{print $1}' | xargs -n1 git show --stat | head")
                    "git log --oneline -20 | grep -v Merge | awk '{print $1}' | xargs -n1 git show --stat | head"))
     (should (equal (funcall line "python3 -c \"import os; print(1)\" 2>&1 | tail")
                    "python3 -c ‹1› 2>&1 | tail"))
     (should (equal (funcall line "cat > app.py <<'EOF'\nx=1\nEOF\npython3 - <<'PY'\nimport os\nPY")
                    "cat > app.py << ‹1›; python3 - << ‹2›"))
     (should (equal (funcall line "if true; then echo a; else echo b; fi")
                    "if true; then echo a; else echo b; fi"))
     ;; A line break inside a string is one.
     (should (equal (funcall line "git commit -m \"one\n\ntwo\"")
                    "git commit -m \"one⏎⏎two\""))
     ;; Highlighted as shell.
     (should (get-text-property 0 'face (vigil-command-line "echo hi | tail"))))))

(defconst vigil-command-tests--man
  "GREP(1)                     General Commands Manual                    GREP(1)

NAME
     grep, egrep, fgrep - file pattern
     searcher

DESCRIPTION
     -c, --count
             Only a count of selected lines is written to standard output.
             This option is ignored if -c, -L, or -n is given.

     -n, --line-number
             Each output line is preceded by its relative line number in the
             file, starting at line 1.  The line number counter is reset.

     --color[=when]
             Mark up the matching text.
"
  "A manual as `man' prints it, its overstrike gone.")

(defconst vigil-command-tests--help
  "cd: cd [-L|[-P [-e]] [-@]] [dir]
    Change the shell working directory.

    Options:
      -L\tforce symbolic links to be followed
      -P\tuse the physical directory structure
"
  "A builtin's help, as bash prints it.")

(ert-deftest vigil-command-reads-manuals ()
  (should (equal (vigil-command--manual-summary vigil-command-tests--man)
                 "file pattern searcher"))
  (should (equal (vigil-command--manual-summary vigil-command-tests--help)
                 "Change the shell working directory."))
  (let ((man vigil-command-tests--man))
    (should (equal (vigil-command--manual-option man "-n")
                   "Each output line is preceded by its relative line number in the file, starting at line 1."))
    (should (equal (vigil-command--manual-option man "--line-number")
                   (vigil-command--manual-option man "-n")))
    ;; Under its own heading, not where another option's text names it.
    (should (string-prefix-p "Only a count" (vigil-command--manual-option man "-c")))
    (should (equal (vigil-command--manual-option man "--color") "Mark up the matching text."))
    (should-not (vigil-command--manual-option man "-z")))
  (should (equal (vigil-command--manual-option vigil-command-tests--help "-P")
                 "use the physical directory structure")))

(ert-deftest vigil-command-explains-programs-and-options ()
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   (cl-letf (((symbol-function 'vigil-command--manual)
              (lambda (name)
                (pcase name
                  ("grep" vigil-command-tests--man)
                  ("cd" vigil-command-tests--help)))))
     (should (equal (vigil-command-explain
                     "cd /tmp && grep -cn x f | grep --color=never -z y | ./run.sh -q -- -n")
                    '(("cd" "Change the shell working directory." nil)
                      ("grep" "file pattern searcher"
                       (("-c" . "Only a count of selected lines is written to standard output.")
                        ("-n" . "Each output line is preceded by its relative line number in the file, starting at line 1.")
                        ("--color=never" . "Mark up the matching text.")
                        ("-z")))
                      ("./run.sh" nil (("-q")))))))))

(ert-deftest vigil-command-gives-man-only-names ()
  (should (vigil-command--name-p "git-log"))
  (should-not (vigil-command--name-p "-rf"))
  (should-not (vigil-command--name-p "./run.sh"))
  (should-not (vigil-command--name-p "/etc/passwd"))
  (should-not (vigil-command--name-p "a b")))

(ert-deftest vigil-command-inspected-and-toggled ()
  (skip-unless (executable-find vigil-command-shfmt))
  (vigil-command-tests--fresh
   (let* ((command "cd /tmp && python3 -c 'print(1)'")
          (call (vigil-call--make :name "Bash" :cwd "/tmp"
                                  :input `((command . ,command))
                                  :response '((stdout . "1\n"))))
          (vigil-explain-commands nil)
          (vigil-commands-as-given nil))
     (with-temp-buffer
       (vigil--render call)
       (should (string-prefix-p "$ cd /tmp && python3 -c ‹1›\n" (buffer-string)))
       (should (string-match-p "^‹1› python3 -c\nprint(1)\n\nOutput\n1\n" (buffer-string)))
       (should (string-match-p "e explain  t as given" mode-line-format))
       (should (eq (key-binding "e") #'vigil-toggle-explain))
       (should (eq (key-binding "t") #'vigil-toggle-as-given)))
     (let ((vigil-commands-as-given t))
       (with-temp-buffer
         (vigil--render call)
         (should (string-prefix-p (concat "$ " command "\n") (buffer-string)))
         (should-not (string-match-p "‹1›" (buffer-string)))))
     ;; The context draws every call at once: there, as given.
     (with-temp-buffer
       (vigil--insert-body call)
       (should (string-prefix-p (concat "$ " command "\n") (buffer-string)))))))

(ert-deftest vigil-command-finds-the-scripts-a-command-names ()
  "The files a command's words name, where they are scripts: the program,
what a wrapper is given to run, one named after a `cd'.  Not a file that is
not there, one that is data, or a word the shell would have to expand."
  (skip-unless (executable-find vigil-command-shfmt))
  (let* ((home (file-name-as-directory (file-truename (make-temp-file "vigil-scripts" t))))
         (vigil-command--named (make-hash-table :test #'equal))
         (vigil-command--headers (make-hash-table :test #'equal))
         (file (lambda (name text)
                 (make-directory (file-name-directory (expand-file-name name home)) t)
                 (with-temp-file (expand-file-name name home) (insert text)))))
    (unwind-protect
        (progn
          (funcall file "tools/heavy.sh" "#!/usr/bin/env bash\n# Run a heavy command.\n# Waits.\nset -u\nexec \"$@\"\n")
          (funcall file "e2e/run.sh" "#!/bin/zsh\n# usage: run.sh <before|after>\necho $1\n")
          (funcall file "bin/tool" "#!/usr/bin/env python3\n\"\"\"Count things.\n\nSlowly.\"\"\"\nprint(1)\n")
          (funcall file "plain.py" "import sys\n")
          (funcall file "data.json" "{}\n")
          (funcall file "blob.sh" "#!/bin/sh\n\0\0\n")
          (should (equal (vigil-command-scripts
                          "tools/heavy.sh e2e/run.sh after 2>&1 | tail -20" home)
                         (list (concat home "tools/heavy.sh") (concat home "e2e/run.sh"))))
          (should (equal (vigil-command-scripts
                          "cd e2e && nice ./run.sh \"$X\" data.json missing.sh; python3 ../plain.py"
                          home)
                         (list (concat home "e2e/run.sh") (concat home "plain.py"))))
          (should-not (vigil-command-scripts "cat data.json blob.sh | wc -l" home))
          ;; What each says it is.
          (should (equal (vigil-command-script-header (concat home "tools/heavy.sh"))
                         "Run a heavy command.\nWaits."))
          (should (equal (vigil-command-script-header (concat home "bin/tool"))
                         "Count things.\n\nSlowly."))
          (should-not (vigil-command-script-header (concat home "plain.py")))
          (should (equal (vigil-command-summary "tools/heavy.sh e2e/run.sh after" home)
                         "usage: run.sh <before|after>"))
          (should (equal (vigil-command-summary "tools/heavy.sh python3 plain.py" home)
                         "Run a heavy command."))
          ;; Changed since: what it says now.
          (funcall file "tools/heavy.sh" "#!/bin/sh\n# Another thing altogether.\n")
          (set-file-times (concat home "tools/heavy.sh") (time-add nil 5))
          (should (equal (vigil-command-script-header (concat home "tools/heavy.sh"))
                         "Another thing altogether."))
          ;; Shown under the command, last, each under its name; `s' off, not.
          (with-temp-buffer
            (let ((vigil--tidy t) (vigil-show-scripts t)
                  (vigil-command-script-lines 2))
              (vigil--render-bash '((command . "bin/tool && e2e/run.sh after"))
                                  '((stdout . "printed")) home))
            (let ((text (buffer-substring-no-properties (point-min) (point-max))))
              (should (string-match-p
                       (concat "^printed\n\nScripts\n\n.*bin/tool  5 lines, as it is now\n"
                               "#!/usr/bin/env python3\n\"\"\"Count things\\.\n… 3 more lines\n"
                               "\n.*e2e/run\\.sh  3 lines, as it is now\n#!/bin/zsh\n")
                       text))))
          (with-temp-buffer
            (let ((vigil--tidy t) (vigil-show-scripts nil))
              (vigil--render-bash '((command . "bin/tool")) '((stdout . "printed")) home))
            (should-not (string-match-p "Scripts" (buffer-string)))))
      (delete-directory home t))))

;;; vigil-command-tests.el ends here
