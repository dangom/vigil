;;; vigil-grammars-tests.el --- The grammars files are highlighted by -*- lexical-binding: t; -*-

;; Two kinds of test.  What is built and where, with Emacs's builder stood
;; in for: nothing is fetched.  And what a file looks like highlighted by
;; the grammars themselves: those are built the first time this is run,
;; into the directory vigil keeps them in, and are there every time after.
;; Where they cannot be built -- no network, no compiler, an Emacs that
;; names no source -- those tests are skipped, and say so.
;;
;;   emacs -Q --batch -L emacs -l tests/vigil-grammars-tests.el \
;;         -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'vigil-grammars)
(require 'vigil-command)
(require 'vigil-purpose)

(defun vigil-grammars-tests--faces (text)
  "The faces in TEXT, each once."
  (let ((faces nil) (position 0))
    (while (< position (length text))
      (dolist (face (ensure-list (get-text-property position 'face text)))
        (cl-pushnew face faces))
      (setq position (or (next-single-property-change position 'face text)
                         (length text))))
    faces))

(ert-deftest vigil-grammars-builds-only-what-is-missing ()
  "What is missing is built into vigil's directory, from the source Emacs
names; what is there is left; and one Emacs names no source for is said."
  (skip-unless (and (fboundp 'treesit-available-p) (treesit-available-p)))
  (require 'treesit)
  (let* ((vigil-grammars-directory (make-temp-file "vigil-grammars" t))
         (vigil-grammars '(there wanted nameless broken))
         (treesit-language-source-alist '((wanted "https://example.invalid/wanted")
                                          (broken "https://example.invalid/broken")))
         (there '(there))
         (built nil))
    (unwind-protect
        (cl-letf (((symbol-function 'vigil-grammars-there-p)
                   (lambda (language) (and (memq language there) t)))
                  ((symbol-function 'treesit-install-language-grammar)
                   (lambda (language &optional directory)
                     (push (cons language directory) built)
                     ;; Asked while vigil's directory is among those looked in.
                     (should (member vigil-grammars-directory treesit-extra-load-path))
                     (when (eq language 'wanted) (push language there)))))
          (should (equal (vigil-grammars-missing) '(wanted nameless broken)))
          (should (equal (vigil-grammars-install)
                         '((wanted . built) (nameless . unknown) (broken . failed))))
          (should (equal (reverse built)
                         `((wanted . ,vigil-grammars-directory)
                           (broken . ,vigil-grammars-directory))))
          (should (equal (vigil-grammars-said '((wanted . built) (nameless . unknown)
                                                (broken . failed)))
                         "built: wanted; could not be built: broken; this Emacs names no source for: nameless"))
          (should (equal (vigil-grammars-said nil) "Every grammar is there"))
          ;; Asked again: only what is still missing.
          (setq built nil)
          (vigil-grammars-install)
          (should (equal (mapcar #'car built) '(broken))))
      (delete-directory vigil-grammars-directory t))))

(ert-deftest vigil-grammars-never-asks-while-showing ()
  "A mode whose grammar is missing leaves the text as it is, and asks nothing:
though Emacs, left to itself, would ask whether to install it."
  (skip-unless (and (fboundp 'treesit-ensure-installed) (treesit-available-p)))
  ;; A language whose grammar is on this machine nowhere.
  (pcase-let* ((vigil-grammars-directory (make-temp-file "vigil-grammars" t))
               (`(,language . ,mode)
                (seq-find (lambda (pair) (not (vigil-grammars-there-p (car pair))))
                          '((java . java-ts-mode) (lua . lua-ts-mode) (ruby . ruby-ts-mode))))
               (treesit-auto-install-grammar 'ask)
               (asked nil))
    (skip-unless language)
    (unwind-protect
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) (setq asked t) nil)))
          (treesit-ensure-installed language)
          (should asked)
          (setq asked nil)
          (should-not (vigil-grammars-tests--faces (vigil-command-fontify "x = 1\n" mode)))
          (should-not asked))
      (delete-directory vigil-grammars-directory t))))

(defun vigil-grammars-tests--ready ()
  "Whether every grammar vigil wants is there, building those that are not."
  (and (fboundp 'treesit-available-p) (treesit-available-p)
       (or (null (vigil-grammars-missing))
           (progn (vigil-grammars-install)
                  (null (vigil-grammars-missing))))))

(ert-deftest vigil-grammars-highlight-what-emacs-has-no-other-mode-for ()
  "With the grammars there, a file of each language is highlighted by its
name, in a fresh Emacs that was told nothing of them."
  (skip-unless (vigil-grammars-tests--ready))
  (pcase-dolist (`(,file ,text ,face)
                 '(("src/main.rs" "fn main() { let x = \"s\"; }\n" font-lock-keyword-face)
                   ("src/a.ts" "function g(a: number): string { return 'x'; }\n"
                    font-lock-keyword-face)
                   ("src/a.tsx" "const a = <div>{1}</div>;\n" font-lock-keyword-face)
                   ("cmd/main.go" "package main\nfunc f() int { return 1 }\n"
                    font-lock-keyword-face)
                   ("go.mod" "module x // ours\n\ngo 1.22\n" font-lock-comment-face)
                   ("ci.yaml" "a: 1\nb: \"two\"\n" font-lock-string-face)
                   ("Dockerfile" "FROM alpine\nRUN echo hi\n" font-lock-keyword-face)
                   ("CMakeLists.txt" "project(foo)\nset(A 1)\n" font-lock-function-call-face)
                   ("README.md" "# Title\n\nSome `code`.\n" markdown-ts-heading-1)))
    (ert-info ((format "%s" file))
      (let ((mode (vigil-command-mode-for file text)))
        (should mode)
        (should (memq face (vigil-grammars-tests--faces
                            (vigil-command-fontify text mode))))))))

(ert-deftest vigil-grammars-a-file-is-highlighted-by-its-first-line ()
  "A file with no mode by its name has the one its `#!' line names."
  (should (eq (vigil-command-mode-for "bin/vigil" "#!/usr/bin/env bash\necho hi\n")
              'sh-mode))
  (should (eq (vigil-command-mode-for "tool" "#!/usr/bin/python3\nx = 1\n") 'python-mode))
  (should (eq (vigil-command-mode-for "tool" "#!/usr/bin/env -S python3 -u\nx = 1\n")
              'python-mode))
  ;; Its name first; and neither, none.
  (should (eq (vigil-command-mode-for "a.el" "#!/bin/sh\n") 'emacs-lisp-mode))
  (should-not (vigil-command-mode-for "notes" "just text\n"))
  (should-not (vigil-command-mode-for nil nil)))

(ert-deftest vigil-grammars-a-file-a-command-printed-is-a-file ()
  "A command that only printed one file, or lines of it, names the file."
  (pcase-dolist (`(,command ,file)
                 '(("cat src/a.rs" "src/a.rs")
                   ("sed -n '1,80p' emacs/vigil-tokens.el" "emacs/vigil-tokens.el")
                   ("sed -n 12p a.el" "a.el")
                   ("head -50 foo.py" "foo.py")
                   ("tail -n 20 x.ts" "x.ts")
                   ("cat a.el | head -20" "a.el")
                   ("cat a.el 2>/dev/null" "a.el")
                   ("cd /x && sed -n '10,20p' b/c.go" "b/c.go")
                   ;; Numbered, searched, changed, two files, or no file.
                   ("cat -n a.el" nil)
                   ("sed -n '/foo/p' a.el" nil)
                   ("sed 's/a/b/' a.el" nil)
                   ("sed -n 1,80p a.el && grep -n def a.el" nil)
                   ("cat a.el b.el" nil)
                   ("make test" nil)))
    (ert-info (command)
      (should (equal (vigil-purpose-printed-file command) file)))))

(provide 'vigil-grammars-tests)
;;; vigil-grammars-tests.el ends here
