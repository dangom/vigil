;;; vigil-kept.el --- The files a command named, as they were -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, processes

;;; Commentary:

;; An agent writes a script to /tmp and runs it, sends what it prints to a
;; file there, and waits.  The command says only the names.  By the time
;; anyone asks what is taking so long, or what took so long, the script has
;; been changed or is gone.
;;
;; `vigil hook' keeps such files: those a command names outside the
;; directory it runs in, text and small, as they were when the command began
;; and again when it ended (bin/vigil, VIGIL_FILES_MAX).  Each report of the
;; call says which.  This shows them where the call is shown, under what it
;; printed:
;;
;;   - a file as the command found it;
;;   - what the command changed in it, as a diff, or all of it where it was
;;     not there before;
;;   - while the command runs, the end of a file as it is now, where it has
;;     changed since: what it has written so far.
;;
;; Under a file's name is the call that last wrote it before this one, where
;; one of the same agent did: the Write that made the script, the command
;; that sent its output there.  RET on it opens that call.
;;
;; RET on a file's name shows the whole of it as it was kept.  A file that
;; was not kept -- too big, not text, or never there -- is named and no more.
;;
;; On `vigil-call-body-functions'.  Needs vigil.el.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vigil)

(defcustom vigil-kept-directory (vigil-base-data-directory "files")
  "Where `vigil hook' keeps the files commands named.
The program's VIGIL_FILES_DIR."
  :type 'directory
  :group 'vigil)

(defcustom vigil-kept-lines 40
  "How many lines of a kept file are shown under a command; RET shows all."
  :type 'natnum
  :group 'vigil)

(defcustom vigil-kept-now-lines 15
  "How many of its last lines are shown of a file a running command is changing."
  :type 'natnum
  :group 'vigil)

(defface vigil-kept-note '((t :inherit shadow))
  "What is said of a kept file beside its name."
  :group 'vigil)

(defun vigil-kept--file (entry)
  "Where the file ENTRY names was kept, if it was and is still there."
  (when-let* ((sha (alist-get 'sha entry))
              ((stringp sha))
              ((string-match-p "\\`[0-9a-f]\\{16,\\}\\'" sha))
              (file (expand-file-name (concat (substring sha 0 2) "/" sha)
                                      vigil-kept-directory))
              ((file-readable-p file)))
    file))

(defun vigil-kept--text (file)
  "What is in FILE, as text."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8))
      (insert-file-contents file))
    (buffer-string)))

(defun vigil-kept--entries (call)
  "The files CALL's command named elsewhere: ((PATH BEFORE . AFTER) ...).
BEFORE and AFTER are what the hook said of PATH as the command began and as
it ended, either of which may be nil.  In the order they were named."
  (let (entries)
    (dolist (entry (vigil-call-files-before call))
      (when-let* ((path (alist-get 'path entry)) ((stringp path)))
        (push (list path entry) entries)))
    (dolist (entry (vigil-call-files-after call))
      (when-let* ((path (alist-get 'path entry)) ((stringp path)))
        (if-let* ((known (assoc path entries)))
            (setcdr (cdr known) entry)
          (push (cons path (cons nil entry)) entries))))
    (nreverse entries)))

(defun vigil-kept-shown (call)
  "The files of CALL that are shown as they were kept: their names."
  (cl-loop for (path before . after) in (vigil-kept--entries call)
           when (or (vigil-kept--file before) (vigil-kept--file after))
           collect path))

(defun vigil-kept--show (path file)
  "Show the whole of FILE, PATH as it was kept, in the mode PATH would be in."
  (let ((buffer (get-buffer-create (format "*vigil kept: %s*"
                                           (file-name-nondirectory path))))
        (text (vigil-kept--text file)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (vigil-command-fontify text (vigil-command-mode-for path text))))
      (special-mode)
      (setq header-line-format
            (format " %s   q close  l back" (abbreviate-file-name path)))
      (goto-char (point-min))
      (vigil-show-mode 1))
    (vigil-show-buffer buffer)))

(defun vigil-kept--heading (path note &optional file)
  "Insert PATH as a heading saying NOTE; a button showing FILE where it is kept."
  (insert "\n")
  (if file
      (insert-text-button (abbreviate-file-name path)
                          'face 'bold 'follow-link t
                          'help-echo "RET: all of it, as it was kept"
                          'action (lambda (_) (vigil-kept--show path file)))
    (insert (propertize (abbreviate-file-name path) 'face 'bold)))
  (insert (propertize (concat "  " note "\n") 'face 'vigil-kept-note)))

(defun vigil-kept--insert-text (path text &optional last)
  "Insert TEXT, what PATH held, highlighted: its first lines, or its LAST ones."
  (let* ((lines (split-string (string-trim-right text) "\n"))
         (limit (if last vigil-kept-now-lines vigil-kept-lines))
         (more (- (length lines) limit))
         (mode (vigil-command-mode-for path text)))
    (when (and last (> more 0))
      (insert (propertize (format "… %d lines above\n" more)
                          'face 'vigil-kept-note)))
    (insert (vigil-command-fontify
             (string-join (cond ((<= more 0) lines)
                                (last (last lines limit))
                                (t (take limit lines)))
                          "\n")
             ;; The end of a file is not where its mode can be told.
             (and (not last) mode))
            "\n")
    (when (and (not last) (> more 0))
      (insert (propertize (format "… %d more lines\n" more) 'face 'vigil-kept-note)))))

(defun vigil-kept--diff (before after)
  "What differs from the file BEFORE to the file AFTER, as a diff's hunks; or nil."
  (with-temp-buffer
    (let ((status (ignore-errors
                    (call-process "diff" nil t nil "-u" before after))))
      (when (eq status 1)
        (goto-char (point-min))
        ;; Past the two lines naming files that have no names worth saying.
        (forward-line 2)
        (string-trim-right (buffer-substring (point) (point-max)))))))

(defun vigil-kept--writes-p (call path)
  "Whether CALL wrote the file PATH, going by what it was given.
A tool that writes files, given it; or a command that sends what it prints
there, copies or moves something there, or edits it in place."
  (let* ((input (vigil-call-input call))
         (cwd (or (vigil-call-cwd call) "/"))
         (file (and (consp input) (alist-get 'file_path input)))
         (command (and (consp input) (alist-get 'command input))))
    (cond
     ((and (stringp file)
           (member (vigil-call-name call) '("Write" "Edit" "MultiEdit" "NotebookEdit")))
      (equal (expand-file-name file cwd) path))
     ((stringp command)
      (cl-some
       (lambda (name)
         (let ((there (concat "['\"]?" (regexp-quote name)
                              "\\(?:['\"]\\|[ \t\n;|&)]\\|\\'\\)")))
           (or (string-match-p (concat "\\(?:>>?|?\\|\\_<tee\\(?:[ \t]+-a\\)?\\)[ \t]*" there)
                               command)
               (string-match-p (concat "\\_<\\(?:cp\\|mv\\|install\\)\\_>[^|;&\n]*[ \t]"
                                       "['\"]?" (regexp-quote name)
                                       "['\"]?[ \t]*\\(?:[;|&\n]\\|\\'\\)")
                               command)
               (and (string-match-p
                     "\\_<\\(?:sed\\|perl\\)\\_>[^|;&\n]*[ \t]-[a-zA-Z]*i" command)
                    (string-match-p (concat "[ \t]" there) command)))))
       (delete-dups (list path (abbreviate-file-name path))))))))

(defun vigil-kept--writer (path call)
  "The call that last wrote the file PATH before CALL, of the same agent; or nil.
Of the agent whose call is being drawn (`vigil--rendering-agent')."
  (when-let* ((agent vigil--rendering-agent)
              ((buffer-live-p agent))
              (order (buffer-local-value 'vigil--order agent)))
    (let (writer)
      (catch 'reached
        (dolist (other order)
          (when (eq other call) (throw 'reached nil))
          (when (ignore-errors (vigil-kept--writes-p other path))
            (setq writer other))))
      writer)))

(defun vigil-kept--insert-writer (path call)
  "Say which call last wrote the file PATH before CALL, where one did.
A line that opens it."
  (when-let* ((writer (vigil-kept--writer path call))
              (agent vigil--rendering-agent))
    (insert (propertize "  written by " 'face 'vigil-kept-note))
    (insert-text-button
     (format "%s  %s" (vigil-call-name writer) (vigil--summary writer))
     'follow-link t
     'help-echo "RET: the call that wrote it"
     'action (lambda (_) (vigil-inspect writer agent)))
    (insert (propertize
             (concat (if (vigil-call-start writer)
                         (format-time-string "  %H:%M:%S" (vigil-call-start writer))
                       "")
                     "\n")
             'face 'vigil-kept-note))))

(defun vigil-kept--size (entry)
  "How big the file ENTRY names was, said; or nil."
  (when-let* ((bytes (alist-get 'bytes entry)) ((numberp bytes)))
    (file-size-human-readable bytes)))

(defun vigil-kept--now (path call reference)
  "Insert what PATH holds now, where CALL is still running and it has changed.
Since REFERENCE, what the hook said of it as the command began, if anything.
The end of it: what the command has written to it so far."
  (when-let* (((null (vigil-call-response call)))
              (attributes (file-attributes path))
              ((file-regular-p path))
              (changed (float-time (file-attribute-modification-time attributes)))
              ((or (null (alist-get 'mtime reference))
                   (> changed (+ 0.001 (alist-get 'mtime reference)))))
              (size (file-attribute-size attributes)))
    (vigil-kept--heading
     path (format "now · %s · %s ago"
                  (file-size-human-readable size)
                  (vigil--for (max 0 (- (float-time) changed)))))
    (if (> size (* 4 1024 1024))
        (insert (propertize "(too big to show)\n" 'face 'vigil-kept-note))
      (let ((text (ignore-errors (vigil-kept--text path))))
        (if (or (null text) (string-search "\0" text))
            (insert (propertize "(not text)\n" 'face 'vigil-kept-note))
          (vigil-kept--insert-text path text t))))
    t))

(defun vigil-kept-insert (call)
  "Insert the files CALL's command named elsewhere, as they were kept.
On `vigil-call-body-functions'."
  (when-let* ((entries (and (vigil-call-p call) (vigil-kept--entries call))))
    (insert "\n")
    (vigil--section "Files")
    (pcase-dolist (`(,path ,before . ,after) entries)
      (let ((was (vigil-kept--file before))
            (became (vigil-kept--file after))
            (ended (vigil-call-response call)))
        (cond
         ;; As the command found it.
         (was
          (vigil-kept--heading
           path (format "before · %s" (vigil-kept--size before)) was)
          (vigil-kept--insert-writer path call)
          (vigil-kept--insert-text path (vigil-kept--text was)))
         ((alist-get 'bytes before)
          (vigil-kept--heading
           path (format "before · %s · not kept" (vigil-kept--size before)))
          (vigil-kept--insert-writer path call))
         (before
          (vigil-kept--heading path "before · not there")))
        ;; As it left it.
        (cond
         ((and was became (not (equal was became)))
          (vigil-kept--heading path "changed" became)
          (insert (vigil-command-fontify (or (vigil-kept--diff was became) "") #'diff-mode)
                  "\n"))
         ((and became (not was))
          (vigil-kept--heading
           path (format "after · %s" (vigil-kept--size after)) became)
          (vigil-kept--insert-text path (vigil-kept--text became)))
         ((and was ended after (not (alist-get 'bytes after)))
          (vigil-kept--heading path "after · removed"))
         ((and (not was) (not became) after (alist-get 'bytes after)
               (not (alist-get 'bytes before)))
          (vigil-kept--heading
           path (format "after · %s · not kept" (vigil-kept--size after)))))
        ;; And, while it runs, as it is now.
        (vigil-kept--now path call before)))))

(add-hook 'vigil-call-body-functions #'vigil-kept-insert)

(provide 'vigil-kept)
;;; vigil-kept.el ends here
