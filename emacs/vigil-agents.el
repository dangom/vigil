;;; vigil-agents.el --- Every agent, and what each is doing -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, processes

;;; Commentary:

;; `M-x vigil-agents': every session that has reported, one a line, those at
;; work first.  For each: how it stands, its repository, which prompt it is
;; on and for how long, how many subagents it has out, what changed since
;; that prompt, the prompt, and what it is doing now -- or, done, the first
;; line of what it answered.
;;
;;   ▶ at work   it was prompted, or went on after a subagent, and has not
;;               replied
;;   ◌ quiet     at work, and nothing heard of it for `vigil-agents-quiet'
;;               seconds with no call going: waiting to be allowed
;;               something, or gone
;;   ● done      it replied: it is your turn
;;   ○ new       it began, and was given no prompt
;;
;; RET opens the session at point (`M-x vigil'), `l' its changes, followed
;; as they are made, `u' its subagents, and `o' goes to its agent's buffer,
;; where it is open in this Emacs.  `a' lists those not heard of for
;; `vigil-agents-recent' hours as well.  The list reads itself again while
;; it is on show.
;;
;; A fork (vigil-fork.el) says what it was forked from, under its name.  The
;; run that makes one reports under a name of the fork's own, and the agent
;; then opened on it may report under another: of two sessions that are one
;; conversation, the one last heard of is listed.
;;
;; It is read from each session's reports by its name (vigil-survey.el) and
;; from the snapshots kept of its repository: no agent need be open here,
;; nothing is asked of one, and no snapshot is taken to draw it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vigil-ui)
(require 'vigil-snapshot)
(require 'vigil-status)

;;;; Options

(defcustom vigil-agents-recent 24
  "For how many hours after it was last heard of a session is listed.
`\\<vigil-agents-mode-map>\\[vigil-agents-toggle-all]' lists the rest as well."
  :type 'number :group 'vigil)

(defcustom vigil-agents-quiet 600
  "After how many seconds of nothing heard an agent at work is said to be quiet.
One with a call still going is at work however long that takes."
  :type 'number :group 'vigil)

(defcustom vigil-agents-refresh 3
  "Every how many seconds the list reads itself again, while it is on show."
  :type 'number :group 'vigil)

;;;; What is known of a session

(defvar vigil-agents--known (make-hash-table :test #'equal)
  "What was last read of each session, by its name: (HEARD . SUMMARY).")

(defun vigil-agents--heard (session)
  "When SESSION last reported anything, in seconds since the epoch; or nil."
  (when-let* ((directory (vigil-survey--directory session))
              (attributes (file-attributes directory)))
    (float-time (file-attribute-modification-time attributes))))

(defun vigil-agents--changes (session root turn)
  "What changed in ROOT since SESSION's TURN began: (FILES ADDED REMOVED), or nil.
Between the snapshot kept at its prompt and the last kept of the session:
none is taken to say so."
  (ignore-errors
    (when-let* ((own (seq-filter (lambda (snapshot)
                                   (equal (plist-get snapshot :host) session))
                                 (vigil-snapshot-list root)))
                (base (cl-find-if
                       (lambda (snapshot)
                         (and (equal (plist-get snapshot :event) "UserPromptSubmit")
                              (< (abs (- (plist-get snapshot :time)
                                         (plist-get turn :start)))
                                 5)))
                       own :from-end t))
                (to (car (last own)))
                (changes (vigil-review-changes root (plist-get base :commit)
                                               (plist-get to :commit))))
      (pcase-let ((`(,_ ,_ ,_ ,added ,removed) (vigil-review--totals changes)))
        (list (length changes) added removed)))))

(defun vigil-agents--read (session heard)
  "What SESSION's reports say of it now, HEARD being when it last reported.
A plist: :session; :heard; :root, its repository; :state, `working', `done'
or `new'; :turn, the index of its last turn, and :since, when that began;
:prompt, its text; :going, the calls still going; :doing, what the last of
its agent's own is about; :replied, when, and :reply, what; :subagents, how
many it has at work; :changes, (FILES ADDED REMOVED) since the prompt;
:conversation, the id of the one it last reported of; :origin, what it was
forked from, in a few words, if it was."
  (let* ((turns (vigil-status-turns session))
         (turn (car (last turns)))
         (steps (car (last (vigil-survey-turns session 1))))
         ;; What its agent itself last did: a subagent goes on after a reply.
         (last (car (last (seq-remove #'vigil-survey-step-agent steps))))
         (reply (plist-get turn :reply))
         (calls (plist-get turn :calls))
         (own (seq-remove #'vigil-survey-step-agent calls))
         (root (ignore-errors (vigil-status--find-root session))))
    (list :session session :heard heard :root root
          :state (cond ((null turn) 'new)
                       ((and last (eq (vigil-survey-step-kind last) 'reply)) 'done)
                       (t 'working))
          :turn (plist-get turn :index)
          :since (plist-get turn :start)
          :prompt (and turn (vigil-survey-step-text (plist-get turn :prompt)))
          :going (seq-filter #'vigil-status--running-p calls)
          :doing (when-let* ((call (car (last own))))
                   (or (vigil-survey-step-text call) (vigil-survey-step-name call)))
          :replied (and reply (vigil-survey-step-time reply))
          :reply (and reply (vigil-survey-step-text reply))
          :subagents (cl-count 'running (vigil-survey-subagents session)
                               :key (lambda (subagent) (plist-get subagent :status)))
          :changes (and root turn (vigil-agents--changes session root turn))
          :conversation (vigil-fork-conversation session)
          :origin (vigil-fork-origin-said session t))))

(defun vigil-agents-summary (session)
  "What is known of SESSION now: a plist, as `vigil-agents--read' gives it.
Read again only when the session has reported since it was last read."
  (let ((heard (vigil-agents--heard session))
        (known (gethash session vigil-agents--known)))
    (if (and known (equal (car known) heard))
        (cdr known)
      (cdr (puthash session
                    (cons heard (ignore-errors (vigil-agents--read session heard)))
                    vigil-agents--known)))))

(defun vigil-agents--state (summary)
  "How the agent of SUMMARY stands now: `working', `quiet', `done' or `new'.
Quiet is at work with nothing heard for `vigil-agents-quiet' seconds and no
call going."
  (let ((state (plist-get summary :state)))
    (if (and (eq state 'working)
             (null (plist-get summary :going))
             (= 0 (or (plist-get summary :subagents) 0))
             (plist-get summary :heard)
             (> (- (float-time) (plist-get summary :heard)) vigil-agents-quiet))
        'quiet
      state)))

(defun vigil-agents-list (&optional all)
  "A summary of every session heard of in the last `vigil-agents-recent' hours.
Of every session there are reports of, with ALL.  Those at work first, and
then the one last heard of first."
  (let* ((now (float-time))
         (rank (lambda (summary)
                 (pcase (vigil-agents--state summary)
                   ('working 0) ('quiet 1) (_ 2))))
         (found (delq nil
                      (mapcar (lambda (session)
                                (when-let* ((heard (vigil-agents--heard session))
                                            ((or all
                                                 (< (- now heard)
                                                    (* 3600 vigil-agents-recent)))))
                                  (vigil-agents-summary session)))
                              (vigil-survey-sessions)))))
    ;; Of two that are one conversation, the one last heard of.
    (setq found
          (seq-remove
           (lambda (summary)
             (when-let* ((id (plist-get summary :conversation)))
               (cl-some (lambda (other)
                          (and (not (eq other summary))
                               (equal (plist-get other :conversation) id)
                               (> (or (plist-get other :heard) 0)
                                  (or (plist-get summary :heard) 0))))
                        found)))
           found))
    (sort found (lambda (a b)
                  (let ((ra (funcall rank a)) (rb (funcall rank b)))
                    (or (< ra rb)
                        (and (= ra rb)
                             (> (or (plist-get a :heard) 0)
                                (or (plist-get b :heard) 0)))))))))

;;;; Drawing them

(defvar-local vigil-agents--all nil
  "Whether sessions not heard of for `vigil-agents-recent' hours are listed.")
(defvar-local vigil-agents--timer nil "The timer that reads the list again.")
(defvar-local vigil-agents--drawn nil "What the list last drew, to tell a change.")

(defconst vigil-agents--states
  '((working "▶" vigil-ui-busy "at work")
    (quiet "◌" vigil-ui-bad "quiet")
    (done "●" vigil-ui-good "done")
    (new "○" vigil-ui-dim "new"))
  "How each state is said: (STATE CHARACTER FACE NAME).")

(defun vigil-agents--columns (width)
  "The columns a session is listed in, in WIDTH columns of room.
With less than 110, without its repository, its subagents and what changed."
  (let ((wide (>= width 110)))
    (append '((:title "") (:title "Session"))
            (and wide '((:title "In")))
            '((:title "#" :right t) (:title "For" :right t))
            (and wide '((:title "Subs" :right t) (:title "Changed")))
            '((:title "Prompt" :flex t) (:title "Now, or answered")))))

(defun vigil-agents--cells (summary width)
  "What SUMMARY says in each of the columns `vigil-agents--columns' gives WIDTH."
  (let* ((wide (>= width 110))
         (state (vigil-agents--state summary))
         (said (assq state vigil-agents--states))
         (now (float-time))
         (root (plist-get summary :root))
         (changes (plist-get summary :changes))
         (going (plist-get summary :going))
         (subagents (or (plist-get summary :subagents) 0)))
    (append
     (list (propertize (concat (nth 1 said) " " (nth 3 said)) 'face (nth 2 said))
           (concat (propertize (plist-get summary :session) 'face 'vigil-ui-strong)
                   (if (plist-get summary :origin)
                       (propertize (concat "  ⑂ " (plist-get summary :origin))
                                   'face 'vigil-ui-kind-subagent)
                     "")))
     (and wide (list (if root (file-name-nondirectory (directory-file-name root)) "")))
     (list
          (if (plist-get summary :turn) (number-to-string (plist-get summary :turn)) "")
          ;; At work: for how long.  Done: how long ago.
          (pcase state
            ('working (vigil-status--duration (- now (plist-get summary :since))))
            ('quiet (propertize (vigil-status--ago (plist-get summary :heard))
                                'face 'vigil-ui-bad))
            ('done (propertize (vigil-status--ago (or (plist-get summary :replied)
                                                      (plist-get summary :heard)))
                               'face 'vigil-ui-dim))
            (_ "")))
     (and wide (list (if (> subagents 0)
                         (propertize (number-to-string subagents)
                                     'face 'vigil-ui-kind-subagent)
                       "")
                     (if changes
                         (concat (number-to-string (car changes)) " "
                                 (vigil-ui-lines-changed (nth 1 changes) (nth 2 changes)))
                       "")))
     (list
          (or (vigil-survey--line (plist-get summary :prompt)) "")
          (vigil-ui-cut
           (pcase state
             ((or 'working 'quiet)
              (cond (going
                     (propertize
                      (concat (if (cdr going) (format "%d calls: " (length going)) "")
                              (or (vigil-survey-step-text (car (last going))) "a call"))
                      'face 'vigil-ui-busy))
                    ((plist-get summary :doing)
                     (propertize (concat "after: " (plist-get summary :doing))
                                 'face 'vigil-ui-dim))
                    (t "")))
             ('done (propertize (or (vigil-survey--line (plist-get summary :reply)) "")
                                'face 'vigil-ui-dim))
             (_ ""))
           (max 12 (min 44 (/ width 5))))))))

(defun vigil-agents--line-of (session)
  "Where SESSION's line begins in this buffer, or nil."
  (save-excursion
    (goto-char (point-min))
    (while (and (not (eobp))
                (not (equal (get-text-property (point) 'vigil-agents-session) session)))
      (forward-line 1))
    (and (not (eobp)) (point))))

(defun vigil-agents--render ()
  "Draw the list again, keeping point on the session it is on."
  (let* ((inhibit-read-only t)
         (here (get-text-property (point) 'vigil-agents-session))
         (line (line-number-at-pos))
         (summaries (vigil-agents-list vigil-agents--all))
         (width (vigil-ui-width))
         (count (lambda (state)
                  (cl-count state summaries :key #'vigil-agents--state)))
         (others (- (length (vigil-survey-sessions)) (length summaries))))
    (erase-buffer)
    (vigil-ui-begin)
    (setq header-line-format
          (vigil-ui-header
           (propertize "Agents" 'face 'vigil-ui-strong)
           (format "%d at work" (funcall count 'working))
           (and (> (funcall count 'quiet) 0)
                (propertize (format "%d quiet" (funcall count 'quiet)) 'face 'vigil-ui-bad))
           (format "%d done" (funcall count 'done))
           (propertize (format-time-string "%H:%M:%S") 'face 'vigil-ui-dim)))
    (if (null summaries)
        (insert "No session has reported"
                (if vigil-agents--all "" (format " in the last %s hours" vigil-agents-recent))
                ".\n")
      (vigil-ui-insert-table
       (vigil-agents--columns width)
       (mapcar (lambda (summary) (vigil-agents--cells summary width)) summaries)
       (mapcar (lambda (summary)
                 (list 'vigil-agents-session (plist-get summary :session)))
               summaries)
       width))
    (insert "\n"
            (propertize
             (concat
              (cond (vigil-agents--all "Every session there are reports of.  ")
                    ((> others 0)
                     (format "%s not heard of for %s hours %s left out.  "
                             (vigil-ui-plural others "session") vigil-agents-recent
                             (if (= others 1) "is" "are")))
                    (t ""))
              "RET opens one, l its changes, u its subagents, o its agent; a lists "
              (if vigil-agents--all "the recent alone" "every one") ".\n")
             'face 'vigil-ui-dim))
    (goto-char (point-min))
    (if-let* ((found (and here (vigil-agents--line-of here))))
        (goto-char found)
      (forward-line (1- line)))
    (vigil-ui-windows-to-point)))

(defun vigil-agents--tick (buffer)
  "Read the list in BUFFER again, if it is on show; stop, if it is gone."
  (if (not (buffer-live-p buffer))
      (cancel-function-timers #'vigil-agents--tick)
    (when (get-buffer-window buffer t)
      (with-current-buffer buffer
        (ignore-errors (vigil-agents--render))))))

;;;; Its commands

(defun vigil-agents--session ()
  "The session at point, or an error."
  (or (get-text-property (point) 'vigil-agents-session)
      (user-error "No session on this line")))

(defun vigil-agents-open ()
  "Open the session at point: every way of looking at it."
  (interactive)
  (vigil (vigil-agents--session)))

(defun vigil-agents-changes ()
  "Show what the session at point is changing now, followed as it is made."
  (interactive)
  (vigil (vigil-agents--session))
  (vigil-status-show-changes))

(defun vigil-agents-subagents ()
  "Show the subagents of the session at point."
  (interactive)
  (vigil (vigil-agents--session))
  (vigil-status-show-subagents))

(defun vigil-agents-visit ()
  "Go to the buffer the agent of the session at point is in."
  (interactive)
  (let ((session (vigil-agents--session)))
    (pop-to-buffer (or (vigil-status--agent session)
                       (user-error "%s is not open in this Emacs" session)))))

(defun vigil-agents-toggle-all ()
  "List every session there are reports of, or those heard of lately alone."
  (interactive)
  (setq vigil-agents--all (not vigil-agents--all))
  (vigil-agents--render))

(defun vigil-agents-refresh ()
  "Read every session again, now."
  (interactive)
  (clrhash vigil-agents--known)
  (vigil-agents--render))

(defun vigil-agents--stop ()
  "Stop reading this buffer's list again."
  (when (timerp vigil-agents--timer)
    (cancel-timer vigil-agents--timer)
    (setq vigil-agents--timer nil)))

(defvar vigil-agents-mode-map (make-sparse-keymap)
  "Keys of the list of agents.")

(define-key vigil-agents-mode-map (kbd "RET") #'vigil-agents-open)
(define-key vigil-agents-mode-map (kbd "l") #'vigil-agents-changes)
(define-key vigil-agents-mode-map (kbd "u") #'vigil-agents-subagents)
(define-key vigil-agents-mode-map (kbd "o") #'vigil-agents-visit)
(define-key vigil-agents-mode-map (kbd "a") #'vigil-agents-toggle-all)
(define-key vigil-agents-mode-map (kbd "g") #'vigil-agents-refresh)
(define-key vigil-agents-mode-map (kbd "n") #'next-line)
(define-key vigil-agents-mode-map (kbd "p") #'previous-line)

(define-derived-mode vigil-agents-mode special-mode "Vigil agents"
  "Every agent that has reported, and what each is doing.
\\<vigil-agents-mode-map>\\[vigil-agents-open] opens the session at point, \\[vigil-agents-changes] what it is changing now, \\[vigil-agents-subagents] its
subagents, and \\[vigil-agents-visit] goes to its agent's buffer.  \\[vigil-agents-toggle-all] lists the sessions
not heard of lately as well, and \\[vigil-agents-refresh] reads every one again."
  (vigil-ui-fit #'vigil-agents--render)
  (add-hook 'kill-buffer-hook #'vigil-agents--stop nil t))

;;;###autoload
(defun vigil-agents ()
  "List every agent that has reported, and what each is doing now."
  (interactive)
  (let ((buffer (get-buffer-create "*vigil agents*")))
    (with-current-buffer buffer
      (unless (derived-mode-p 'vigil-agents-mode)
        (vigil-agents-mode))
      (vigil-agents--render)
      ;; On the first of them, where point is on none.
      (unless (get-text-property (point) 'vigil-agents-session)
        (when-let* ((first (text-property-not-all (point-min) (point-max)
                                                  'vigil-agents-session nil)))
          (goto-char first)))
      (vigil-agents--stop)
      (setq vigil-agents--timer
            (run-with-timer vigil-agents-refresh vigil-agents-refresh
                            #'vigil-agents--tick buffer)))
    (pop-to-buffer-same-window buffer)))

(provide 'vigil-agents)
;;; vigil-agents.el ends here
