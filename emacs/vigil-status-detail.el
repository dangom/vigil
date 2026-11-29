;;; vigil-status-detail.el --- What is at point in `M-x vigil', beside it -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, processes

;;; Commentary:

;; `M-x vigil' (vigil-status.el) is lists.  What the line at point led to is
;; drawn here, in full, in a buffer of its own shown in a window beside,
;; which follows point: a prompt with its calls and reply, a reply alone, a
;; command, a file's diff, a commit, what a prompt added to the context, a
;; sector of the context.
;;
;; That buffer has nothing of its own: it is given what the session's buffer
;; knows each time it is drawn (`vigil-status--shared').

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vigil-ui)
(require 'vigil-status-session)
(require 'vigil-status-views)

;; The commands of a session's buffer that work here too (vigil-status.el).
(declare-function vigil-status-act "vigil-status")
(declare-function vigil-status-visit "vigil-status")
(declare-function vigil-status-copy "vigil-status")

;;;; What is at point

(defconst vigil-status--shared
  '(vigil-status--session vigil-status--root vigil-status--turns vigil-status--built
    vigil-status--commits vigil-status--live vigil-status--branch vigil-status--known
    vigil-status--view vigil-status--wrote vigil-status--subagents
    vigil-status--context)
  "What a session's buffer knows that the window beside it draws from.")

(defvar-local vigil-status--detail-of nil "The session's buffer this one is beside.")

(defvar-local vigil-status--detail-thing nil "What this buffer shows: (KIND . WHAT).")

(defun vigil-status--thing ()
  "What is at point, to show beside the list: (KIND . WHAT), or nil.
A commit, a file, a call in the list of commands, a subagent, or a turn:
its answer alone in the answers view, and what it added to the context in
the context view; there, a sector of the context as well."
  (let ((sector (get-text-property (point) 'vigil-status-sector))
        (subagent (get-text-property (point) 'vigil-status-subagent))
        (commit (get-text-property (point) 'vigil-status-commit))
        (file (get-text-property (point) 'vigil-status-file))
        (call (get-text-property (point) 'vigil-status-call))
        (program (get-text-property (point) 'vigil-status-program))
        (turn (get-text-property (point) 'vigil-status-turn)))
    (cond ((and sector (eq vigil-status--view 'context)) (cons 'sector sector))
          ((and program (eq vigil-status--view 'programs)) (cons 'program program))
          ((and subagent (eq vigil-status--view 'subagents))
           (cons 'subagent subagent))
          (commit (cons 'commit commit))
          (file (cons 'file file))
          ((and call (eq vigil-status--view 'commands)) (cons 'call call))
          (turn (cons (pcase vigil-status--view
                        ('answers 'answer)
                        ('context 'context)
                        (_ 'turn))
                      turn)))))

;;;; Drawing it

(defun vigil-status--detail-header (&rest parts)
  "Say PARTS, strings or nil, in this buffer's header line."
  (setq header-line-format (apply #'vigil-ui-header parts)))

(defun vigil-status--detail-turn (turn answer)
  "Insert TURN, a turn of the session, in full; its ANSWER alone if non-nil."
  (let* ((reply (plist-get turn :reply))
         (after (nth 2 (vigil-status--built-after turn)))
         (width (vigil-ui-width)))
    (vigil-status--detail-header
      (propertize (format "Prompt %d" (plist-get turn :index)) 'face 'vigil-ui-strong)
     (vigil-status--clock (plist-get turn :start))
     (vigil-status--took-cell turn)
     (and (not answer) (vigil-status--counts (plist-get turn :calls)))
     (and after (not answer)
          (concat (vigil-ui-plural (length after) "file") " "
                  (cadr (vigil-status--turn-after turn)))))
    (if answer
        (progn
          (insert (propertize (concat (vigil-ui-cut (vigil-survey-step-text
                                                     (plist-get turn :prompt))
                                                    (- width 2))
                                      "\n\n")
                              'face 'vigil-ui-dim))
          (when reply
            (vigil-ui-block (vigil-ui-markdown (vigil-survey-step-text reply)) 0
                            'vigil-ui-dim
                            'vigil-status-turn (plist-get turn :index)
                            'vigil-status-text (vigil-survey-step-text reply))))
      ;; The turn as a timeline, as wide as there is room, from its
      ;; beginning to its end.
      (let* ((cells (max 10 (- width 4)))
             (took (vigil-status--took-cell turn)))
        (insert "  " (vigil-status--timeline turn cells) "\n"
                (propertize (concat "  0"
                                    (make-string (max 1 (- cells 1 (string-width took))) ?\s)
                                    took "\n")
                            'face 'vigil-ui-dim)
                (vigil-status--timeline-legend) "\n\n"))
      (when-let* ((commands (seq-filter (lambda (call)
                                          (eq (vigil-survey-step-kind call) 'command))
                                        (plist-get turn :calls))))
        (vigil-ui-sheet `(("Its commands" . ,(vigil-status--tally commands))))
        (insert "\n"))
      (vigil-status--insert-turn turn 0)
      (when after
        (insert (propertize "Changed after it\n" 'face 'vigil-ui-dim))
        (pcase-let ((`(,_ . ,rows)
                     (vigil-ui-table (vigil-status--changes-columns)
                                     (mapcar #'vigil-status--change-cells after)
                                     width)))
          (dolist (change after)
            (insert (propertize (concat (pop rows) "\n")
                                'vigil-status-file (plist-get change :file)))))))))

(defun vigil-status--detail-context (turn)
  "Insert what TURN, a turn of the session, added to its agent's context.
Of what sectors, and each thing it added, the biggest first."
  (let* ((entry (assq (plist-get turn :index) (plist-get vigil-status--context :turns)))
         (items (cddr entry))
         (kept (seq-remove #'vigil-tokens-item-gone items))
         (width (vigil-ui-width)))
    (vigil-status--detail-header
     (propertize (format "Prompt %d" (plist-get turn :index)) 'face 'vigil-ui-strong)
     (vigil-status--clock (plist-get turn :start))
     (and entry (format "added %s" (vigil-tokens-said (vigil-tokens-sum items))))
     (and (cadr entry) (format "%s after it" (vigil-tokens-said (cadr entry)))))
    (insert (propertize (concat (vigil-ui-cut (vigil-survey-step-text (plist-get turn :prompt))
                                              (- width 2))
                                "\n\n")
                        'face 'vigil-ui-dim))
    (if (null items)
        (insert (propertize "Nothing is known of what it added to the context.\n"
                            'face 'vigil-ui-dim))
      (insert "  " (vigil-status--sectors-bar (vigil-tokens-by-sector items)
                                              (max 10 (- width 4)))
              "\n\n")
      (vigil-status--insert-sectors (vigil-tokens-by-sector items) width)
      (unless (= (length kept) (length items))
        (insert "\n")
        (vigil-ui-sheet
         `(("In it now" . ,(if kept
                               (format "%s of that; the rest was summarized away"
                                       (vigil-tokens-said (vigil-tokens-sum kept)))
                             "none of it: it was summarized away")))))
      (let ((biggest (vigil-status--biggest items vigil-status-context-biggest)))
        (vigil-ui-heading "What it added" (format "the biggest first, %d of %d"
                                                  (length biggest) (length items)))
        (vigil-status--insert-items biggest width)))))

(defun vigil-status--detail-sector (sector)
  "Insert what is of SECTOR in the session's agent's context now.
The files it read or wrote, each with when and under which prompts, and
each thing, the biggest first."
  (when-let* ((ledger (plist-get vigil-status--context :ledger)))
    (let* ((items (vigil-tokens-items ledger))
           (of (seq-filter (lambda (item) (eq (vigil-tokens-item-sector item) sector))
                           items))
           (width (vigil-ui-width)))
      (vigil-status--detail-header
       (concat (vigil-status--sector-mark sector) " "
               (propertize (vigil-status--sector-name sector) 'face 'vigil-ui-strong))
       (format "%s tokens" (vigil-tokens-said (vigil-tokens-sum of)))
       (format "%d%% of the context"
               (round (* 100 (/ (vigil-tokens-sum of)
                                (max 1.0 (vigil-tokens-sum items))))))
       (vigil-ui-plural (length of) "thing"))
      (insert (propertize (concat (or (nth 2 (assq sector vigil-tokens-sectors)) "") "\n\n")
                          'face 'vigil-ui-dim))
      (vigil-status--insert-sector sector items width (vigil-status--context-turns) 0))))

(defun vigil-status--detail-program (name)
  "Insert the program NAME: the commands of the session that used it."
  (when-let* ((rows (cdr (assoc name (vigil-status--programs)))))
    (pcase-let ((`(,uses ,took ,mean ,longest) (vigil-status--measures rows))
                (where (vigil-status--program-where name))
                (failed (cl-count 'failed rows
                                  :key (lambda (row) (vigil-survey-step-status (cdr row)))))
                (with nil))
      ;; What else the commands that used it used.
      (pcase-dolist (`(,other . ,theirs) (vigil-status--programs))
        (unless (equal other name)
          (let ((shared (cl-count-if (lambda (row) (memq (cdr row) (mapcar #'cdr rows)))
                                     theirs)))
            (when (> shared 0) (push (cons other shared) with)))))
      (setq with (sort (nreverse with) (lambda (a b) (> (cdr a) (cdr b)))))
      (vigil-status--detail-header
       (propertize name 'face 'vigil-ui-strong)
       (format "in %s" (vigil-ui-plural (string-to-number uses) "command"))
       (and (not (string-empty-p took)) (format "%s in all" took)))
      (vigil-ui-sheet
       `(("Where" . ,(if (string-empty-p where)
                         "not on the path now, and no file of the repository"
                       where))
         ("Took" . ,(and (not (string-empty-p took))
                         (format "%s in all, %s each on average, %s at most"
                                 took mean longest)))
         ("Led" . ,(let ((led (vigil-status--led name rows)))
                     (if led
                         (format "%s, %s: where it was not only given another's output"
                                 (vigil-ui-plural (length led) "of them" "of them")
                                 (vigil-status--duration (vigil-status--rows-took led)))
                       "none of them: it was only given what another printed")))
         ("Failed" . ,(and (> failed 0)
                           (propertize (format "%d of them" failed) 'face 'vigil-ui-bad)))
         ("With" . ,(and with
                         (concat
                          (mapconcat (pcase-lambda (`(,other . ,count))
                                       (format "%s %d" other count))
                                     (seq-take with 8) "   ")
                          (if (> (length with) 8)
                              (format "   and %d more" (- (length with) 8))
                            ""))))))
      (vigil-ui-heading "The commands that used it" "the longest first")
      (vigil-status--insert-program-commands rows (vigil-ui-width)))))

(defun vigil-status--detail-call (id)
  "Insert the call ID: a command of the session, and how it went."
  (let (found)
    (dolist (turn vigil-status--turns)
      (dolist (call (plist-get turn :calls))
        (when (equal (vigil-survey-step-id call) id)
          (setq found (cons turn call)))))
    (pcase-let ((`(,turn . ,call) found))
      (when call
        (vigil-status--detail-header
          (propertize (or (vigil-survey-step-name call) "Call") 'face 'vigil-ui-strong)
         (vigil-status--clock (vigil-survey-step-time call))
         (vigil-status--duration (vigil-status--took call))
         (let ((state (vigil-status--state-said call)))
           (and (not (string-empty-p state)) state)))
        (let* ((command (vigil-survey-step-command call))
               (said (vigil-survey-step-text call)))
          ;; Why, in its agent's words, where it said: not the command again.
          (when (or (null command)
                    (not (equal said (vigil-survey--line command 120))))
            (vigil-ui-block (or said "") 0 'vigil-ui-kind-command
                            'vigil-status-call id)
            (insert "\n"))
          (when command
            (vigil-status--insert-command command id)
            (vigil-status--insert-purpose call)))
        (vigil-ui-sheet
         `(("Prompt" . ,(format "%d  %s" (plist-get turn :index)
                                (vigil-ui-cut (vigil-survey-step-text (plist-get turn :prompt))
                                              (- (vigil-ui-width) 14))))
           ("Began" . ,(format "%s, %s into the turn"
                               (vigil-status--clock (vigil-survey-step-time call) t)
                               (vigil-status--duration
                                (max 0 (- (vigil-survey-step-time call)
                                          (plist-get turn :start))))))
           ("Took" . ,(let ((took (vigil-status--duration (vigil-status--took call))))
                        (if (string-empty-p took) "not known: it reported no end" took)))
           ("Context" . ,(when-let* ((ledger (plist-get vigil-status--context :ledger))
                                     (item (gethash id (vigil-tokens-ledger-calls ledger)))
                                     ((>= (vigil-tokens-size item) 0.5)))
                           (let ((reads (vigil-tokens-reads ledger item)))
                             (format "%s tokens of it%s%s"
                                     (vigil-tokens-said (vigil-tokens-size item))
                                     (if (> reads 0)
                                         (format ", read by %s since: %s carried"
                                                 (vigil-ui-plural reads "request")
                                                 (vigil-tokens-said
                                                  (vigil-tokens-carried ledger item)))
                                       "")
                                     (if (vigil-tokens-item-gone item)
                                         "; since summarized away"
                                       "")))))))
        (insert "\n" (propertize "RET opens the call, with what it printed, where its agent is open.\n"
                                 'face 'vigil-ui-dim))))))

(defun vigil-status--detail-subagent (subagent)
  "Insert SUBAGENT, one of the session's, in full: its own thread."
  (let* ((width (vigil-ui-width))
         (cells (max 10 (- width 4)))
         (took (concat (vigil-status--duration (vigil-status--subagent-took subagent))
                       (if (eq (plist-get subagent :status) 'running) "…" "")))
         (state (vigil-status--subagent-state subagent)))
    (vigil-status--detail-header
     (propertize (format "Subagent: %s" (or (plist-get subagent :type) "?"))
                 'face 'vigil-ui-strong)
     (vigil-status--clock (plist-get subagent :start))
     took
     (and (not (string-empty-p state)) state)
     (and (plist-get subagent :turn) (format "under prompt %d" (plist-get subagent :turn)))
     (and (plist-get subagent :background) "not waited for"))
    (when (plist-get subagent :calls)
      (insert "  " (vigil-status--timeline (vigil-status--subagent-turn subagent) cells
                                           (plist-get subagent :calls))
              "\n"
              (propertize (concat "  0"
                                  (make-string (max 1 (- cells 1 (string-width took))) ?\s)
                                  took "\n")
                          'face 'vigil-ui-dim)
              (vigil-status--timeline-legend) "\n\n"))
    (vigil-status--insert-subagent subagent 0)))

(defun vigil-status--detail-file (file)
  "Insert FILE: what is changing in it now, as a diff."
  (let* ((live vigil-status--live)
         (change (cl-find file (plist-get live :changes)
                          :key (lambda (change) (plist-get change :file)) :test #'equal))
         (time (vigil-status--file-time file))
         (lines (and live (gethash file (plist-get live :diffs)))))
    (vigil-status--detail-header
      (propertize file 'face 'vigil-ui-strong)
     (and change (vigil-ui-lines-changed (plist-get change :added)
                                         (plist-get change :removed)))
     (and time (vigil-status--ago time))
     (and live (vigil-status--live-since)))
    (cond
     (lines (vigil-status--insert-diff file lines))
     (change
      ;; One whose diff was not kept: asked of git now.
      (vigil-status--insert-diff
       file (split-string
             (or (vigil-git vigil-status--root "diff" "--no-renames"
                            (plist-get (plist-get live :base) :commit)
                            (plist-get (plist-get live :to) :commit) "--" file)
                 "")
             "\n")))
     (t (insert (propertize "It does not differ now from when changes are counted from.\n"
                            'face 'vigil-ui-dim))))))

(defun vigil-status--detail-commit (hash)
  "Insert the commit HASH: what it says, and which files it changed."
  (let* ((commit (cl-find hash vigil-status--commits
                          :key (lambda (commit) (plist-get commit :hash)) :test #'equal))
         (text (vigil-git vigil-status--root "show" "--stat" "--format=%B" hash))
         (parts (split-string (or text "") "\n\n+ " t)))
    (vigil-status--detail-header
      (propertize (concat "Commit " (substring hash 0 7)) 'face 'vigil-ui-strong)
     (and commit (vigil-status--clock (plist-get commit :time)))
     (and commit (vigil-status--refs-said (plist-get commit :refs))))
    (when (plist-get commit :versions)
      (vigil-ui-sheet `(("Changelog" . ,(propertize
                                         (string-join (plist-get commit :versions) " ")
                                         'face 'vigil-ui-good))))
      (insert "\n"))
    (vigil-ui-block (string-trim (car parts)) 0 'vigil-ui-dim
                    'vigil-status-commit hash)
    (when (cdr parts)
      (insert "\n" (propertize "Changed\n" 'face 'vigil-ui-dim))
      (dolist (line (split-string (string-join (cdr parts) "\n") "\n" t))
        (insert "  " (string-trim-left line) "\n")))))

(defun vigil-status--detail-render ()
  "Draw this buffer, the one beside a session's, again."
  (let ((inhibit-read-only t)
        (thing vigil-status--detail-thing))
    (remove-overlays)
    (erase-buffer)
    (vigil-ui-begin)
    (setq header-line-format nil)
    (pcase thing
      (`(,(or 'turn 'answer) . ,index)
       (when-let* ((turn (cl-find index vigil-status--turns
                                  :key (lambda (turn) (plist-get turn :index)))))
         (vigil-status--detail-turn turn (eq (car thing) 'answer))))
      (`(context . ,index)
       (when-let* ((turn (cl-find index vigil-status--turns
                                  :key (lambda (turn) (plist-get turn :index)))))
         (vigil-status--detail-context turn)))
      (`(sector . ,sector) (vigil-status--detail-sector sector))
      (`(program . ,name) (vigil-status--detail-program name))
      (`(commit . ,hash) (vigil-status--detail-commit hash))
      (`(file . ,file) (vigil-status--detail-file file))
      (`(call . ,id) (vigil-status--detail-call id))
      (`(subagent . ,id)
       (when-let* ((subagent (vigil-status--subagent id)))
         (vigil-status--detail-subagent subagent)))
      (_ (insert (propertize "What is at point in the list is shown here.\n"
                             'face 'vigil-ui-dim))))
    (goto-char (point-min))
    ;; From its beginning, in every window it shows in: a window keeps its
    ;; own place, which was in what was here before.
    (dolist (window (get-buffer-window-list (current-buffer) nil t))
      (set-window-start window (point-min)))
    (vigil-ui-windows-to-point)))

;;;; Its buffer and its window

(defun vigil-status--detail-name ()
  "What the buffer beside this session's is called."
  (format "*vigil detail: %s*" vigil-status--session))

(defun vigil-status--detail-buffer ()
  "The buffer that shows what is at point in this session's buffer."
  (let ((status (current-buffer))
        (buffer (get-buffer-create (vigil-status--detail-name))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'vigil-status-detail-mode)
        (vigil-status-detail-mode))
      (setq vigil-status--detail-of status))
    buffer))

(defun vigil-status--detail-draw (thing)
  "Draw THING, what is at point in this session's buffer, in the buffer beside.
Gives that buffer."
  (let ((values (mapcar #'symbol-value vigil-status--shared))
        (buffer (vigil-status--detail-buffer)))
    (with-current-buffer buffer
      (cl-mapc #'set vigil-status--shared values)
      (setq vigil-status--detail-thing thing
            default-directory (or vigil-status--root default-directory))
      (vigil-status--detail-render))
    buffer))

(defun vigil-status--detail-window (buffer)
  "Show BUFFER beside this session's buffer, if that is on screen: its window.
To the right where there is room for two side by side, and else below."
  (or (get-buffer-window buffer)
      (when-let* ((window (get-buffer-window (current-buffer))))
        (ignore-errors
          (display-buffer
           buffer
           `((display-buffer-in-direction)
             (window . ,window)
             (direction . ,(if (>= (window-total-width window) 150) 'right 'below))
             (window-width . 0.55)
             (window-height . 0.6)))))))

(defun vigil-status--detail-sync (&optional again)
  "Show what is at point beside this buffer, if it is not what is shown.
With AGAIN, even if it is: what there is to say of it has changed."
  (when (and vigil-status--detail (derived-mode-p 'vigil-status-mode))
    (when-let* ((thing (vigil-status--thing))
                ((or again (not (equal thing vigil-status--detail-shown)))))
      (setq vigil-status--detail-shown thing)
      (vigil-status--detail-window (vigil-status--detail-draw thing)))))

(defun vigil-status--detail-select ()
  "Go to the window beside, where what is at point is shown."
  (vigil-status--detail-sync)
  (when-let* ((buffer (get-buffer (vigil-status--detail-name)))
              (window (or (get-buffer-window buffer)
                          (vigil-status--detail-window buffer))))
    (select-window window)))

(defun vigil-status--detail-goto-diff (line)
  "In the window beside, go to LINE of the diff shown, counting from 0."
  (when-let* ((line line)
              (buffer (get-buffer (vigil-status--detail-name))))
    (with-current-buffer buffer
      (when-let* ((target (text-property-any (point-min) (point-max)
                                             'vigil-status-diff line)))
        (goto-char target)
        (vigil-ui-windows-to-point t)))))

(defun vigil-status--detail-close ()
  "Close the window beside this session's buffer, and its buffer."
  (when-let* ((buffer (get-buffer (vigil-status--detail-name))))
    (dolist (window (get-buffer-window-list buffer nil t))
      (ignore-errors (delete-window window)))
    (kill-buffer buffer))
  (setq vigil-status--detail-shown nil))

;;;; Its keys

(defvar vigil-status-detail-mode-map (make-sparse-keymap)
  "Keys of the buffer beside a session's.")

(define-key vigil-status-detail-mode-map (kbd "RET") #'vigil-status-act)
(define-key vigil-status-detail-mode-map (kbd "o") #'vigil-status-visit)
(define-key vigil-status-detail-mode-map (kbd "w") #'vigil-status-copy)
(define-key vigil-status-detail-mode-map (kbd "n") #'next-line)
(define-key vigil-status-detail-mode-map (kbd "p") #'previous-line)

(define-derived-mode vigil-status-detail-mode special-mode "Vigil detail"
  "What is at point in a session's buffer, in full, beside it.
\\<vigil-status-detail-mode-map>It follows point there.  \\[vigil-status-act] opens what is at point here: a call, or a
line of a diff in its file.  \\[vigil-status-copy] copies the prompt or reply at point.
\\[quit-window] leaves it."
  (vigil-ui-fit #'vigil-status--detail-render))

(provide 'vigil-status-detail)
;;; vigil-status-detail.el ends here
