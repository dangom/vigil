;;; vigil-grammars.el --- The grammars some files are highlighted by -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, languages

;;; Commentary:

;; Emacs highlights some languages only by a tree-sitter grammar: Rust,
;; TypeScript, Go, YAML and others have no mode without one, and a file of
;; theirs that an agent read is shown plain.  A grammar is a library built
;; from its source, and Emacs comes with none.
;;
;; This keeps the ones vigil wants in a directory of vigil's own, built
;; once:
;;
;;   M-x vigil-grammars-install   build those that are missing
;;   M-x vigil-grammars           say which are there
;;   vigil grammars               the first, from a shell
;;
;; Which source each is built from is Emacs's to say, not vigil's: each of
;; its modes names the revision of the grammar it was written for
;; (`treesit-language-source-alist', from Emacs 31).  An Emacs that names
;; none has none built here.
;;
;; Building one clones its source with git and compiles it with the C
;; compiler, which is the only time anything here reaches the network.
;; Nothing is built while something is shown: text is highlighted by the
;; grammars that are there (`vigil-grammars-let'), and Emacs is kept from
;; asking whether to install one.
;;
;; Needs nothing but Emacs, built with tree-sitter.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vigil-base)

(defvar treesit-extra-load-path)
(defvar treesit-language-source-alist)
(defvar treesit-auto-install-grammar)
(declare-function treesit-available-p "treesit.c")
(declare-function treesit-language-available-p "treesit.c")
(declare-function treesit-install-language-grammar "treesit")

(defcustom vigil-grammars-directory (vigil-base-data-directory "grammars")
  "Where the grammars vigil highlights by are kept, once built."
  :type 'directory
  :group 'vigil)

(defcustom vigil-grammars
  '(rust typescript tsx go gomod yaml dockerfile cmake markdown markdown-inline)
  "The languages whose grammars vigil wants: those of files Emacs has no
other mode for.  Each is one `vigil-grammars-libraries' knows."
  :type '(repeat symbol)
  :group 'vigil)

(defconst vigil-grammars-libraries
  '((rust . rust-ts-mode) (typescript . typescript-ts-mode) (tsx . typescript-ts-mode)
    (go . go-ts-mode) (gomod . go-ts-mode) (gowork . go-ts-mode)
    (yaml . yaml-ts-mode) (dockerfile . dockerfile-ts-mode) (cmake . cmake-ts-mode)
    (markdown . markdown-ts-mode) (markdown-inline . markdown-ts-mode)
    (toml . toml-ts-mode) (json . json-ts-mode) (python . python) (bash . sh-script)
    (javascript . js) (jsdoc . js) (c . c-ts-mode) (cpp . c-ts-mode)
    (java . java-ts-mode) (css . css-mode) (html . html-ts-mode)
    (ruby . ruby-ts-mode) (lua . lua-ts-mode) (elixir . elixir-ts-mode)
    (heex . heex-ts-mode) (php . php-ts-mode) (phpdoc . php-ts-mode)
    (c-sharp . csharp-mode))
  "The library of Emacs's that says where each language's grammar is built from.")

(defmacro vigil-grammars-let (&rest body)
  "Run BODY with vigil's grammars among those Emacs finds.
And with Emacs not asking whether to install one that is missing: BODY shows
something, and is not the time to build."
  (declare (indent 0) (debug t))
  `(vigil-grammars--call (lambda () ,@body)))

(defun vigil-grammars--call (function)
  "Call FUNCTION as `vigil-grammars-let' runs its body."
  ;; Here, where both are known to be Emacs's own variables, whatever file
  ;; the body is in.
  (let ((treesit-extra-load-path
         (cons vigil-grammars-directory (bound-and-true-p treesit-extra-load-path)))
        (treesit-auto-install-grammar nil))
    (funcall function)))

(defun vigil-grammars-there-p (language)
  "Whether the grammar of LANGUAGE is one Emacs can use, vigil's or its own."
  (and (fboundp 'treesit-available-p) (treesit-available-p)
       (vigil-grammars-let (treesit-language-available-p language))))

(defun vigil-grammars-missing (&optional languages)
  "Those of LANGUAGES, default `vigil-grammars', whose grammars are not there."
  (seq-remove #'vigil-grammars-there-p (or languages vigil-grammars)))

(defun vigil-grammars--source-p (language)
  "Whether Emacs says where the grammar of LANGUAGE is built from."
  (when-let* ((library (alist-get language vigil-grammars-libraries)))
    (require library nil t))
  (and (boundp 'treesit-language-source-alist)
       (assq language treesit-language-source-alist)
       t))

(defun vigil-grammars-install (&optional languages)
  "Build the grammars of LANGUAGES that are missing, default `vigil-grammars'.
Into `vigil-grammars-directory', where they stay: one that is there is not
built again.  Each from the source Emacs names for it, cloned with git and
compiled.  Gives ((LANGUAGE . HOW) ...) for each that was missing: HOW is
`built'; `unknown', where Emacs names no source for it; or `failed'."
  (interactive)
  (unless (and (fboundp 'treesit-available-p) (treesit-available-p))
    (user-error "This Emacs was built without tree-sitter"))
  (let ((results
         (mapcar
          (lambda (language)
            (cons language
                  (cond
                   ((not (vigil-grammars--source-p language)) 'unknown)
                   (t
                    (make-directory vigil-grammars-directory t)
                    (message "Building the grammar of %s..." language)
                    ;; It warns where it fails, and does not signal; and it
                    ;; looks for what it built among those Emacs finds.
                    (ignore-errors
                      (vigil-grammars-let
                        (treesit-install-language-grammar language
                                                          vigil-grammars-directory)))
                    (if (vigil-grammars-there-p language) 'built 'failed)))))
          (vigil-grammars-missing languages))))
    (when (called-interactively-p 'interactive)
      (message "%s" (vigil-grammars-said results)))
    results))

(defun vigil-grammars-said (results)
  "RESULTS, what `vigil-grammars-install' gave, in a line."
  (if (null results)
      "Every grammar is there"
    (string-join
     (delq nil
           (mapcar (pcase-lambda (`(,how . ,said))
                     (when-let* ((of (mapcar #'car (seq-filter (lambda (result)
                                                                 (eq (cdr result) how))
                                                               results))))
                       (format "%s: %s" said (mapconcat #'symbol-name of " "))))
                   '((built . "built") (failed . "could not be built")
                     (unknown . "this Emacs names no source for"))))
     "; ")))

;;;###autoload
(defun vigil-grammars ()
  "Say which of the grammars vigil wants are there, and which are missing."
  (interactive)
  (let ((missing (vigil-grammars-missing)))
    (message "%s"
             (if missing
                 (format "Missing: %s.  M-x vigil-grammars-install builds them, in %s"
                         (mapconcat #'symbol-name missing " ")
                         (abbreviate-file-name vigil-grammars-directory))
               (format "All %d grammars are there: %s"
                       (length vigil-grammars)
                       (mapconcat #'symbol-name vigil-grammars " "))))))

(defun vigil-grammars-batch ()
  "Build what is missing and say what is there, a line each: for `vigil grammars'.
Ends Emacs, with 1 where one that was wanted is still missing."
  (let* ((results (and (fboundp 'treesit-available-p) (treesit-available-p)
                       (vigil-grammars-install)))
         (missing (vigil-grammars-missing)))
    (dolist (language vigil-grammars)
      (princ (format "  %-8s %s\n"
                     (pcase (alist-get language results)
                       ('built "built")
                       ('failed "failed")
                       ('unknown "unknown")
                       (_ (if (memq language missing) "missing" "ok")))
                     language)))
    (when (memq 'unknown (mapcar #'cdr results))
      (princ (format "Emacs %s names no source for those it does not know: Emacs 31 does.\n"
                     emacs-version)))
    (kill-emacs (if missing 1 0))))

(provide 'vigil-grammars)
;;; vigil-grammars.el ends here
