;;; vigil-show.el --- A look at a buffer, over what is there -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, frames

;;; Commentary:

;; vigil shows a call, a turn, a file or a run in a small frame over the
;; selected one, with the keyboard, and closes it again: cooked's pop-up
;; (cooked-popup.el).  That was the one thing of cooked's vigil could not be
;; loaded without, and it has nothing to do with a terminal.
;;
;; So this is how vigil asks for it.  Where cooked's pop-up can be loaded,
;; each of these is cooked's, and nothing is different.  Where it cannot,
;; the buffer is shown in a window, `q' closes it and goes back to where it
;; was asked for, `l' goes back to what was shown before, and `v' opens what
;; it shows in a window of its own:
;;
;;   (vigil-show-buffer BUFFER)       show BUFFER, and give it the keyboard
;;   (vigil-show-quit)                close it, and go back
;;   (vigil-show-mode 1)              the keys of a buffer shown so
;;   (vigil-show-visit-with FUNCTION) what `v' does in this buffer
;;   (vigil-show-file FILE LINE COL)  show FILE
;;   (vigil-show-showing-p BUFFER)    whether BUFFER is what is on show
;;   (vigil-show-frame)               the frame it is shown in, if it is one
;;
;; Needs nothing but Emacs.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(declare-function cooked-popup-buffer "cooked-popup")
(declare-function cooked-popup-quit "cooked-popup")
(declare-function cooked-popup-mode "cooked-popup")
(declare-function cooked-popup-file "cooked-popup")
(declare-function cooked-popup-showing-p "cooked-popup")
(declare-function cooked-popup-frame "cooked-popup")
(defvar cooked-popup-visit-function)

(defun vigil-show-cooked-p ()
  "Whether cooked's pop-up is there to show things in."
  (or (featurep 'cooked-popup) (require 'cooked-popup nil t)))

;;;; In a window, where there is no pop-up

(defvar vigil-show--buffer nil "The buffer being shown in a window, if one is.")
(defvar vigil-show--return nil "The window `vigil-show-quit' goes back to.")
(defvar vigil-show--history nil "The buffers shown before, the newest first.")
(defvar vigil-show--owned nil "Buffers made here to show files, killed on closing.")

(defvar-local vigil-show--visit nil
  "How \\`v' opens what this buffer shows: see `vigil-show-visit-with'.")

(defun vigil-show--showing ()
  "The buffer being shown in a window, if it is still on show."
  (and (buffer-live-p vigil-show--buffer)
       (get-buffer-window vigil-show--buffer 'visible)
       vigil-show--buffer))

(defun vigil-show--quit ()
  "Close the window showing what is shown, and go back to where it was asked for."
  (interactive)
  (let ((buffer (vigil-show--showing))
        (owned vigil-show--owned))
    (setq vigil-show--buffer nil vigil-show--history nil vigil-show--owned nil)
    (when-let* ((window (and buffer (get-buffer-window buffer 'visible))))
      (quit-window nil window))
    (dolist (made owned)
      (when (buffer-live-p made) (kill-buffer made)))
    (when (window-live-p vigil-show--return)
      (select-window vigil-show--return))
    (setq vigil-show--return nil)))

(defun vigil-show--back ()
  "Go back to what was shown before this."
  (interactive)
  (while (and vigil-show--history (not (buffer-live-p (car vigil-show--history))))
    (pop vigil-show--history))
  (unless vigil-show--history
    (user-error "Nothing was shown before this"))
  (let ((buffer (pop vigil-show--history)))
    (setq vigil-show--buffer buffer)
    (pop-to-buffer-same-window buffer)))

(defun vigil-show--visit ()
  "Open what this buffer shows in a window of its own."
  (interactive)
  (funcall (or vigil-show--visit
               (user-error "Nothing here to open in a window"))))

(defvar vigil-show-plain-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "q") #'vigil-show--quit)
    (define-key map (kbd "l") #'vigil-show--back)
    (define-key map (kbd "v") #'vigil-show--visit)
    map)
  "Keys of a buffer shown in a window, where there is no pop-up.")

(define-minor-mode vigil-show-plain-mode
  "Keys for a buffer `vigil-show-buffer' shows in a window.
\\{vigil-show-plain-mode-map}"
  :lighter nil)

(defun vigil-show--file (file line col)
  "Show FILE read-only in a window, at LINE and COL; and give its buffer.
A copy of it, in the mode it would be visited in: `v' visits the file."
  (let* ((file (expand-file-name file))
         (buffer (generate-new-buffer (format "*vigil: %s*" (file-name-nondirectory file))))
         (mode (assoc-default file auto-mode-alist #'string-match)))
    (with-current-buffer buffer
      (insert-file-contents file)
      (when (and (symbolp mode) (fboundp mode))
        (ignore-errors (delay-mode-hooks (funcall mode))))
      (setq buffer-read-only t
            header-line-format (concat " " (abbreviate-file-name file)
                                       "   q close  v visit"))
      (set-buffer-modified-p nil)
      (when line
        (goto-char (point-min))
        (forward-line (1- line))
        (when col (move-to-column col)))
      (vigil-show-plain-mode 1)
      (setq vigil-show--visit
            (lambda ()
              (let ((line (line-number-at-pos nil t)))
                (vigil-show--quit)
                (find-file-other-window file)
                (goto-char (point-min))
                (forward-line (1- line))))))
    (push buffer vigil-show--owned)
    (vigil-show-buffer buffer)
    (with-selected-window (get-buffer-window buffer)
      (recenter))
    buffer))

;;;; What vigil asks for

(defun vigil-show-buffer (buffer)
  "Show BUFFER over what is there, and give it the keyboard; and give BUFFER.
In cooked's pop-up where there is one, and else in a window.  Asked for
from the buffer being shown, BUFFER takes its place and what was shown can
be gone back to; from anywhere else, `vigil-show-quit' comes back here."
  (if (vigil-show-cooked-p)
      (cooked-popup-buffer buffer)
    (let ((showing (vigil-show--showing)))
      (cond ((eq showing buffer))
            ((and showing (eq (window-buffer) showing))
             (push showing vigil-show--history))
            (t (setq vigil-show--return (selected-window)
                     vigil-show--history nil)))
      (setq vigil-show--buffer buffer)
      (if (and showing (eq (window-buffer) showing))
          (pop-to-buffer-same-window buffer)
        (pop-to-buffer buffer))
      buffer)))

(defun vigil-show-quit ()
  "Close what `vigil-show-buffer' shows, and go back to where it was asked for."
  (interactive)
  (if (vigil-show-cooked-p) (cooked-popup-quit) (vigil-show--quit)))

(defun vigil-show-mode (&optional arg)
  "Turn on in this buffer the keys of one shown by `vigil-show-buffer'.
With ARG not positive, off.  \\`q' closes it, \\`l' goes back to what was
shown before, and \\`v' opens what it shows in a window of its own."
  (if (vigil-show-cooked-p) (cooked-popup-mode arg) (vigil-show-plain-mode arg)))

(defun vigil-show-visit-with (function)
  "Have \\`v' in this buffer call FUNCTION, with nothing, to open what it shows.
FUNCTION closes what is shown itself, with `vigil-show-quit', once it knows
there is something to open."
  (if (vigil-show-cooked-p)
      (setq-local cooked-popup-visit-function function)
    (setq vigil-show--visit function)))

(defun vigil-show-file (file &optional line col)
  "Show FILE at LINE and COL as `vigil-show-buffer' shows a buffer.
Gives the buffer shown, or nil where the file was visited instead."
  (if (vigil-show-cooked-p)
      (cooked-popup-file file line col)
    (vigil-show--file file line col)))

(defun vigil-show-showing-p (buffer)
  "Whether BUFFER is what `vigil-show-buffer' is showing."
  (if (vigil-show-cooked-p)
      (cooked-popup-showing-p buffer)
    (eq (vigil-show--showing) buffer)))

(defun vigil-show-frame ()
  "The frame things are shown in, if they are shown in one of their own."
  (and (featurep 'cooked-popup) (cooked-popup-frame)))

(defun vigil-show-remap-quit (map command)
  "In MAP, have the key that closes what is shown run COMMAND instead."
  (define-key map [remap cooked-popup-quit] command)
  (define-key map [remap vigil-show--quit] command))

(provide 'vigil-show)
;;; vigil-show.el ends here
