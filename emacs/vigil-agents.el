;;; vigil-agents.el --- Every agent, and what each is doing -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, processes

;;; Commentary:

;; `M-x vigil-agents': every session that has reported, one a line, those at
;; work first.  For each: how it stands, for how long, what changed since
;; its last prompt, the prompt, and what it is doing now -- or, done, the
;; first line of what it answered.  How it stands is its mark:
;;
;;   ▶ at work   it was prompted, or went on after a subagent, and has not
;;               replied
;;   ◌ quiet     at work, and nothing heard of it for `vigil-agents-quiet'
;;               seconds with no call going: waiting to be allowed
;;               something, or gone
;;   ● done      it replied: it is your turn
;;   ○ new       it began, and was given no prompt
;;
;; The list is laid out to all of its window's width, and no line of it is
;; wrapped: a name is cut, and the prompt and what is going now share what
;; room the rest leaves.
;;
;; Every session is drawn on the one line of time, the last hour of it, in
;; the characters a turn's timeline is drawn in: when each agent worked, and
;; at what, beside when the others did.  `z' makes that the last quarter of
;; an hour, six hours, or a day.  Under a session are its subagents that
;; worked in that time, a line each, on the same line of time.
;;
;; Under the list is the agent at point, a session's own or a subagent:
;; what it was asked, the calls it has going, its last calls, and what it
;; said.  It follows point, and is read again as the agents report.
;;
;; RET goes into the agent at point: the session (`M-x vigil'), or the
;; subagent alone.  `l' shows the session's changes, followed as they are
;; made, `u' its subagents, `t' its agents at work together
;; (`M-x vigil-team'), and `o' goes to its agent's buffer, where it is open
;; in this Emacs.  `a' lists those not heard of for `vigil-agents-recent'
;; hours as well.  The list reads itself again while it is on show.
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
(require 'vigil-team)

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

(defcustom vigil-agents-span 60
  "How many minutes, up to now, the line of time every agent is drawn on covers.
`\\<vigil-agents-mode-map>\\[vigil-agents-cycle-span]' goes through `vigil-agents-spans'."
  :type 'number :group 'vigil)

(defcustom vigil-agents-spans '(15 60 360 1440)
  "The spans of time, in minutes, the list of agents goes through."
  :type '(repeat number) :group 'vigil)

(defcustom vigil-agents-lane-width 28
  "How many characters wide the line of time each agent is drawn on is, at least.
A fifth of the window where that is more; in a window under 110 columns,
two thirds of this."
  :type 'integer :group 'vigil)

(defcustom vigil-agents-detail t
  "Whether the agent at point is shown in a window by the list, and where.
Under it, which leaves the list the width of the frame; or, with `right',
to its right."
  :type '(choice (const :tag "Under the list" t)
                 (const :tag "To its right" right)
                 (const :tag "Not shown" nil))
  :group 'vigil)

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
many it has at work; :turns, its turns, and :team, its subagents, as
`vigil-status-subagents' gives them; :changes, (FILES ADDED REMOVED) since the prompt;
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
         (team (vigil-status-subagents session turns))
         (root (ignore-errors (vigil-status--find-root session))))
    (list :session session :heard heard :root root :turns turns :team team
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
          :subagents (cl-count 'running team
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
(defvar-local vigil-agents--span nil "How many minutes the line of time covers, here.")
(defvar-local vigil-agents--detail nil "Whether the agent at point is shown by the list.")
(defvar-local vigil-agents--detail-shown nil
  "What the window beside last showed: ((SESSION . AGENT) . HEARD).")

(defconst vigil-agents--states
  '((working "▶" vigil-ui-busy "at work")
    (quiet "◌" vigil-ui-bad "quiet")
    (done "●" vigil-ui-good "done")
    (new "○" vigil-ui-dim "new"))
  "How each state is said: (STATE CHARACTER FACE NAME).")

(defun vigil-agents--span-said ()
  "The span of time this list draws, as the title of a column says it."
  (let ((minutes (or vigil-agents--span vigil-agents-span)))
    (if (< minutes 60)
        (format "Last %dm" minutes)
      (format "Last %gh" (/ minutes 60.0)))))

(defun vigil-agents--window ()
  "The time this list draws, up to now: (FROM . TO), in seconds since the epoch."
  (let ((now (float-time)))
    (cons (- now (* 60 (or vigil-agents--span vigil-agents-span))) now)))

(defun vigil-agents--lane-cells (width)
  "How many characters the line of time is, in WIDTH columns of room."
  (if (>= width 110)
      (max vigil-agents-lane-width (/ width 5))
    (max 8 (/ (* 2 vigil-agents-lane-width) 3))))

(defun vigil-agents--lane (stretches window cells)
  "STRETCHES of an agent's work on WINDOW's line of time, CELLS characters.
Each of STRETCHES is (FROM TO CALLS): the calls it made from when to when.
Blank where it was not at work; where it was, what it was doing, as a
turn's timeline says it."
  (let* ((start (car window))
         (share (/ (- (cdr window) start) (float cells)))
         (lane (make-vector cells " ")))
    (pcase-dolist (`(,from ,to ,calls) stretches)
      (when (and (> to start) (< from (cdr window)))
        (let* ((a (min (1- cells) (max 0 (floor (/ (- from start) share)))))
               (b (min cells (max (1+ a) (ceiling (/ (- to start) share)))))
               (drawn (vigil-status--timeline (list :start (+ start (* a share))
                                                    :end (+ start (* b share)))
                                              (- b a) calls)))
          (dotimes (i (- b a))
            (aset lane (+ a i) (substring drawn i (1+ i)))))))
    (apply #'concat (append lane nil))))

(defun vigil-agents--stretches (summary)
  "When the session of SUMMARY's own agent worked: (FROM TO CALLS), a turn each.
The last to now, while it is at work; one gone quiet, to when it was last
heard of."
  (let* ((turns (plist-get summary :turns))
         (last (car (last turns))))
    (mapcar (lambda (turn)
              (list (plist-get turn :start)
                    (if (and (eq turn last) (eq (vigil-agents--state summary) 'working))
                        (max (plist-get turn :end) (float-time))
                      (plist-get turn :end))
                    (seq-remove #'vigil-survey-step-agent (plist-get turn :calls))))
            turns)))

(defun vigil-agents--team (summary window)
  "The subagents of SUMMARY's session that worked in WINDOW, oldest first.
Those at work, and those last heard of since it began."
  (seq-filter (lambda (subagent)
                (or (eq (plist-get subagent :status) 'running)
                    (> (+ (plist-get subagent :start)
                          (vigil-status--subagent-took subagent))
                       (car window))))
              (plist-get summary :team)))

(defun vigil-agents--width ()
  "How many columns the list is laid out in: those of its window, all of them.
A table is no harder to read for being wide: `vigil-ui-max-width' is for prose."
  (let ((window (or (get-buffer-window (current-buffer) t) (selected-window))))
    (save-excursion
      (max 60 (1- (window-max-chars-per-line window))))))

(defun vigil-agents--ago (time)
  "How long ago TIME was, in a few characters: 40s, 12m, 5h, 3d."
  (let ((seconds (max 0 (- (float-time) time))))
    (concat (cond ((< seconds 60) (format "%ds" (round seconds)))
                  ((< seconds 3600) (format "%dm" (/ seconds 60)))
                  ((< seconds 172800) (format "%dh" (/ seconds 3600)))
                  (t (format "%dd" (/ seconds 86400))))
            " ago")))

(defun vigil-agents--in (summary)
  "The name of the repository SUMMARY's session is in, or nil."
  (when-let* ((root (plist-get summary :root)))
    (file-name-nondirectory (directory-file-name root))))

(defun vigil-agents--row (summary width window)
  "What the line of SUMMARY's session says, in WIDTH columns of room: a plist.
:mark, how it stands; :session; :in, its repository; :for, how long it has
been at work, or how long ago it was done; :lane, its agent's work on
WINDOW's line of time; :changed; :prompt; and :now, what it is doing, or
what it answered."
  (let* ((state (vigil-agents--state summary))
         (said (assq state vigil-agents--states))
         (changes (plist-get summary :changes))
         (going (plist-get summary :going)))
    (list
     :mark (propertize (nth 1 said) 'face (nth 2 said) 'help-echo (nth 3 said))
     :session (concat (propertize (plist-get summary :session) 'face 'vigil-ui-strong)
                      (if (plist-get summary :origin)
                          (propertize (concat " ⑂ " (plist-get summary :origin))
                                      'face 'vigil-ui-kind-subagent)
                        ""))
     :in (vigil-ui-cut (or (vigil-agents--in summary) "") 16)
     ;; At work: for how long.  Done: how long ago.
     :for (pcase state
            ('working (vigil-status--duration (- (float-time) (plist-get summary :since))))
            ('quiet (propertize (vigil-agents--ago (plist-get summary :heard))
                                'face 'vigil-ui-bad))
            ('done (propertize (vigil-agents--ago (or (plist-get summary :replied)
                                                      (plist-get summary :heard)))
                               'face 'vigil-ui-dim))
            (_ ""))
     :lane (vigil-agents--lane (vigil-agents--stretches summary) window
                               (vigil-agents--lane-cells width))
     :changed (if changes
                  (concat (number-to-string (car changes)) " "
                          (vigil-ui-lines-changed (nth 1 changes) (nth 2 changes)))
                "")
     :prompt (or (vigil-survey--line (plist-get summary :prompt)) "")
     :now (pcase state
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
            ('done (propertize (or (vigil-team--gist (plist-get summary :reply)) "")
                               'face 'vigil-ui-dim))
            (_ "")))))

(defun vigil-agents--subagent-row (subagent width window)
  "What the line of SUBAGENT says, under its session's: a plist.
As `vigil-agents--row' gives one, in WIDTH columns, on WINDOW's line of time."
  (let* ((state (plist-get subagent :status))
         (said (or (assq state vigil-team--states) (assq 'done vigil-team--states)))
         (calls (plist-get subagent :calls))
         (from (plist-get subagent :start))
         (took (vigil-status--subagent-took subagent)))
    (list
     :mark (propertize (nth 1 said) 'face (nth 2 said) 'help-echo (nth 3 said))
     :session (propertize (concat "  ↳ " (or (plist-get subagent :type) "subagent"))
                          'face 'vigil-ui-kind-subagent)
     :in ""
     :for (if (eq state 'running)
              (vigil-status--duration took)
            (propertize (vigil-agents--ago (+ from took)) 'face 'vigil-ui-dim))
     :lane (vigil-agents--lane (list (list from (+ from took) calls)) window
                               (vigil-agents--lane-cells width))
     :changed ""
     :prompt (or (vigil-survey--line (plist-get subagent :asked)) "")
     :now (vigil-team--now calls state (plist-get subagent :report)))))

(defun vigil-agents--table (rows summaries width)
  "ROWS, plists as `vigil-agents--row' gives, laid out in WIDTH: (HEADER . LINES).
No line is wider than WIDTH.  A session's name is cut to a fifth of it; what
room the columns of one width leave is shared between the prompt and what
the agent is doing now.  With less than 110, what changed is left out; and
the repository is a column only where a session's name does not say it."
  (let* ((wide (>= width 110))
         (in (and wide
                  (cl-some (lambda (summary)
                             (when-let* ((name (vigil-agents--in summary)))
                               (not (string-search name (plist-get summary :session)))))
                           summaries)))
         (changed (and wide (cl-some (lambda (row)
                                       (not (string-empty-p (plist-get row :changed))))
                                     rows)))
         (columns (append '((:key :mark :title "") (:key :session :title "Session"))
                          (and in '((:key :in :title "In")))
                          '((:key :for :title "For" :right t))
                          (list (list :key :lane :title (vigil-agents--span-said)))
                          (and changed '((:key :changed :title "Changed")))
                          '((:key :prompt :title "Prompt" :flex t)
                            (:key :now :title "Now, or answered"))))
         (cap (max 24 (/ width 5)))
         (rows (mapcar (lambda (row)
                         (let ((row (copy-sequence row)))
                           (plist-put row :session
                                      (truncate-string-to-width (plist-get row :session)
                                                                cap nil nil "…"))))
                       rows))
         (widest (lambda (key title)
                   (apply #'max (string-width title)
                          (mapcar (lambda (row) (string-width (plist-get row key))) rows))))
         ;; What the prompt and what is going now have between them.
         (room (- width 2 (* 2 (1- (length columns)))
                  (apply #'+ (mapcar (lambda (column)
                                       (if (memq (plist-get column :key) '(:prompt :now))
                                           0
                                         (funcall widest (plist-get column :key)
                                                  (plist-get column :title))))
                                     columns))))
         (prompt (min (funcall widest :prompt "Prompt") (max 12 (/ room 2))))
         (now (max 16 (- room prompt))))
    (vigil-ui-table columns
                    (mapcar (lambda (row)
                              (mapcar (lambda (column)
                                        (let ((cell (plist-get row (plist-get column :key))))
                                          (if (eq (plist-get column :key) :now)
                                              (vigil-ui-cut cell now)
                                            cell)))
                                      columns))
                            rows)
                    width)))

(defun vigil-agents--line-of (session &optional agent)
  "Where SESSION's line begins in this buffer, or nil.
With AGENT, the id of a subagent of its, that one's line."
  (save-excursion
    (goto-char (point-min))
    (while (and (not (eobp))
                (not (and (equal (get-text-property (point) 'vigil-agents-session) session)
                          (equal (get-text-property (point) 'vigil-agents-agent) agent))))
      (forward-line 1))
    (and (not (eobp)) (point))))

(defun vigil-agents--render ()
  "Draw the list again, keeping point on the session it is on."
  (let* ((inhibit-read-only t)
         (here (get-text-property (point) 'vigil-agents-session))
         (agent (get-text-property (point) 'vigil-agents-agent))
         (window (vigil-agents--window))
         (rows nil) (properties nil)
         (line (line-number-at-pos))
         (summaries (vigil-agents-list vigil-agents--all))
         (width (vigil-agents--width))
         (count (lambda (state)
                  (cl-count state summaries :key #'vigil-agents--state)))
         (others (- (length (vigil-survey-sessions)) (length summaries))))
    (erase-buffer)
    (vigil-ui-begin)
    (setq header-line-format
          (vigil-ui-header
           (propertize "Agents" 'face 'vigil-ui-strong)
           ;; Each with its mark: what the marks in the list are.
           (propertize (format "▶ %d at work" (funcall count 'working)) 'face 'vigil-ui-busy)
           (and (> (funcall count 'quiet) 0)
                (propertize (format "◌ %d quiet" (funcall count 'quiet)) 'face 'vigil-ui-bad))
           (propertize (format "● %d done" (funcall count 'done)) 'face 'vigil-ui-good)
           (propertize (format-time-string "%H:%M:%S") 'face 'vigil-ui-dim)))
    (if (null summaries)
        (insert "No session has reported"
                (if vigil-agents--all "" (format " in the last %s hours" vigil-agents-recent))
                ".\n")
      (dolist (summary summaries)
        (let ((session (plist-get summary :session)))
          (push (vigil-agents--row summary width window) rows)
          (push (list 'vigil-agents-session session) properties)
          (dolist (subagent (vigil-agents--team summary window))
            (push (vigil-agents--subagent-row subagent width window) rows)
            (push (list 'vigil-agents-session session
                        'vigil-agents-agent (plist-get subagent :id))
                  properties))))
      (setq properties (nreverse properties))
      (pcase-let ((`(,header . ,lines)
                   (vigil-agents--table (nreverse rows) summaries width)))
        (insert header "\n")
        (dolist (line lines)
          (insert (apply #'propertize (concat line "\n") (pop properties)))))
      ;; What the line of time is drawn in, where there is room to say it.
      (let ((legend (vigil-status--timeline-legend)))
        (when (<= (string-width legend) width)
          (insert "\n" legend "\n"))))
    (insert "\n")
    (when-let* ((left (cond (vigil-agents--all "Every session there are reports of.")
                            ((> others 0)
                             (format "%s not heard of for %s hours %s left out."
                                     (vigil-ui-plural others "session") vigil-agents-recent
                                     (if (= others 1) "is" "are"))))))
      (insert (propertize (concat "  " left "\n") 'face 'vigil-ui-dim)))
    (let ((keys `(("RET" . "open") ("TAB" . "the agent at point") ("v" . "show it or not")
                  ("z" . "more time, or less") ("t" . "team") ("l" . "changes")
                  ("u" . "subagents") ("o" . "its buffer")
                  ("a" . ,(if vigil-agents--all "the recent alone" "every session"))
                  ("?" . "the rest")))
          (column 0))
      ;; As many of the keys on a line as it holds.
      (pcase-dolist (`(,key . ,does) keys)
        (let ((size (+ 3 (string-width key) 1 (string-width does))))
          (when (and (> column 0) (> (+ column size) width))
            (insert "\n")
            (setq column 0))
          (insert (if (= column 0) "  " "   ")
                  (propertize key 'face 'vigil-ui-key)
                  (propertize (concat " " does) 'face 'vigil-ui-dim))
          (setq column (+ column size))))
      (insert "\n"))
    (goto-char (point-min))
    (if-let* ((found (and here (or (vigil-agents--line-of here agent)
                                   (vigil-agents--line-of here)))))
        (goto-char found)
      (forward-line (1- line)))
    (vigil-ui-windows-to-point)
    (vigil-agents--fit)))

(defvar-local vigil-agents--fitted nil
  "How many lines the list had when its window was last made as high as it.")

(defun vigil-agents--share (both)
  "How many lines of BOTH, the list's and the agent's under it, are the list's.
As many as it has, between a third and two thirds of them."
  (max (/ both 3) (min (+ 3 (count-lines (point-min) (point-max))) (/ (* 2 both) 3))))

(defun vigil-agents--fit ()
  "Make the list's window as high as the list, where the agent at point is under it.
Once for as many lines as it has: a window you then made higher stays so."
  (let ((lines (count-lines (point-min) (point-max))))
    (unless (eql lines vigil-agents--fitted)
      (when-let* ((window (get-buffer-window (current-buffer)))
                  (below (get-buffer-window "*vigil agents detail*"))
                  ((eq below (window-in-direction 'below window))))
        (setq vigil-agents--fitted lines)
        (let ((both (+ (window-total-height window) (window-total-height below))))
          (ignore-errors
            (window-resize window (- (vigil-agents--share both)
                                     (window-total-height window)))))))))

(defun vigil-agents--tick (buffer)
  "Read the list in BUFFER again, if it is on show; stop, if it is gone."
  (if (not (buffer-live-p buffer))
      (cancel-function-timers #'vigil-agents--tick)
    (when (get-buffer-window buffer t)
      (with-current-buffer buffer
        (ignore-errors (vigil-agents--render))
        (ignore-errors (vigil-agents--detail-sync))))))

;;;; The agent at point, beside the list

(defconst vigil-agents--detail-name "*vigil agents detail*"
  "What the buffer beside the list of agents is called.")

(defun vigil-agents--detail-draw (summary agent)
  "Draw the agent AGENT of SUMMARY's session in the buffer beside; and give that.
AGENT is a subagent's id, or nil for the session's own agent, in its last turn."
  (let* ((turns (plist-get summary :turns))
         (subagent (cl-find agent (plist-get summary :team)
                            :key (lambda (subagent) (plist-get subagent :id))
                            :test #'equal))
         (key (cons (or (and subagent (plist-get subagent :turn))
                        (plist-get (car (last turns)) :index))
                    (and subagent agent)))
         (buffer (get-buffer-create vigil-agents--detail-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'vigil-team-detail-mode)
        (vigil-team-detail-mode))
      (let ((same (and (equal vigil-status--session (plist-get summary :session))
                       (equal vigil-team--detail-of key)))
            (places (mapcar (lambda (window)
                              (list window (window-start window) (window-point window)))
                            (get-buffer-window-list buffer nil t))))
        (unless vigil-status--known
          (setq vigil-status--known (make-hash-table :test #'equal)))
        (setq vigil-status--session (plist-get summary :session)
              vigil-status--root (plist-get summary :root)
              vigil-status--turns turns
              vigil-status--subagents (plist-get summary :team)
              vigil-team--detail-named t
              vigil-team--detail-of key
              default-directory (or vigil-status--root default-directory))
        (vigil-team--detail-render)
        ;; The same agent, read again: whoever reads it stays where they are.
        (pcase-dolist (`(,window ,start ,point) places)
          (set-window-start window (if same (min start (point-max)) (point-min)))
          (set-window-point window (if same (min point (point-max)) (point-min))))))
    buffer))

(defun vigil-agents--detail-sync (&optional again)
  "Show the agent at point beside the list, if it is not what is shown.
Or if its session has reported since it was; and with AGAIN, whatever is shown."
  (when (and vigil-agents--detail (derived-mode-p 'vigil-agents-mode))
    (when-let* ((session (get-text-property (point) 'vigil-agents-session))
                (summary (vigil-agents-summary session))
                (shown (cons (cons session (get-text-property (point) 'vigil-agents-agent))
                             (plist-get summary :heard)))
                ((or again (not (equal shown vigil-agents--detail-shown)))))
      (setq vigil-agents--detail-shown shown)
      (vigil-agents--detail-window (vigil-agents--detail-draw summary (cdar shown))))))

(defun vigil-agents--detail-window (buffer)
  "Show BUFFER by the list of agents, if that is on screen: its window.
Under it, so that the list keeps the width of the frame: the list as high
as its lines, between a third and two thirds of what the two have.  To its
right, where `vigil-agents-detail' is `right'."
  (or (get-buffer-window buffer)
      (when-let* ((window (get-buffer-window (current-buffer))))
        (let* ((both (window-total-height window))
               (list (vigil-agents--share both)))
          (ignore-errors
            (display-buffer
             buffer
             (if (eq vigil-agents-detail 'right)
                 (list '(display-buffer-in-direction)
                       (cons 'window window) '(direction . right) '(window-width . 0.5))
               (list '(display-buffer-in-direction)
                     (cons 'window window) '(direction . below)
                     (cons 'window-height (max 4 (- both list)))))))))))

(defun vigil-agents--detail-close ()
  "Close the window beside the list of agents, and its buffer."
  (when-let* ((buffer (get-buffer vigil-agents--detail-name)))
    (dolist (window (get-buffer-window-list buffer nil t))
      (ignore-errors (delete-window window)))
    (kill-buffer buffer))
  (setq vigil-agents--detail-shown nil))

;;;; Its commands

(defun vigil-agents--session ()
  "The session at point, or an error."
  (or (get-text-property (point) 'vigil-agents-session)
      (user-error "No session on this line")))

(defun vigil-agents-open ()
  "Go into the agent at point: `M-x vigil', of that agent.
A session: every way of looking at it.  A subagent: that subagent alone,
from which `^' goes up to its session."
  (interactive)
  (vigil-status--go (vigil-agents--session)
                    (get-text-property (point) 'vigil-agents-agent)))

(defun vigil-agents-changes ()
  "Show what the session at point is changing now, followed as it is made."
  (interactive)
  (with-current-buffer (vigil-status--go (vigil-agents--session))
    (vigil-status-show-changes)))

(defun vigil-agents-subagents ()
  "Show the subagents of the session at point, at the one at point."
  (interactive)
  (let ((id (get-text-property (point) 'vigil-agents-agent)))
    (with-current-buffer (vigil-status--go (vigil-agents--session))
      (vigil-status-show-subagents)
      (when id (vigil-status--goto-subagent id)))))

(autoload 'vigil-team "vigil-team" "Show a session's agents at work together." t)

(defun vigil-agents-team ()
  "Show the agents of the session at point at work together: its own, and its subagents."
  (interactive)
  (let ((session (vigil-agents--session)))
    (vigil-agents--detail-close)
    (vigil-team session)))

(defun vigil-agents-toggle-detail ()
  "Show the agent at point in a window beside the list, or do not."
  (interactive)
  (setq vigil-agents--detail (not vigil-agents--detail))
  (if vigil-agents--detail
      (vigil-agents--detail-sync t)
    (vigil-agents--detail-close)))

(defun vigil-agents-detail-select ()
  "Go to the window beside, where the agent at point is shown."
  (interactive)
  (setq vigil-agents--detail t)
  (vigil-agents--detail-sync t)
  (when-let* ((window (get-buffer-window vigil-agents--detail-name)))
    (select-window window)))

(defun vigil-agents-cycle-span ()
  "Draw more time, or less: the next of `vigil-agents-spans', up to now."
  (interactive)
  (let ((spans (or vigil-agents-spans (list vigil-agents-span)))
        (span (or vigil-agents--span vigil-agents-span)))
    (setq vigil-agents--span (or (cadr (member span spans)) (car spans)))
    (vigil-agents--render)
    (message "The %s" (downcase (vigil-agents--span-said)))))

(defun vigil-agents-quit ()
  "Leave the list of agents, and the window beside it."
  (interactive)
  (vigil-agents--detail-close)
  (quit-window))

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
(define-key vigil-agents-mode-map (kbd "i") #'vigil-agents-open)
(define-key vigil-agents-mode-map (kbd "TAB") #'vigil-agents-detail-select)
(define-key vigil-agents-mode-map (kbd "v") #'vigil-agents-toggle-detail)
(define-key vigil-agents-mode-map (kbd "z") #'vigil-agents-cycle-span)
(define-key vigil-agents-mode-map (kbd "q") #'vigil-agents-quit)
(define-key vigil-agents-mode-map (kbd "?") #'describe-mode)
(define-key vigil-agents-mode-map (kbd "l") #'vigil-agents-changes)
(define-key vigil-agents-mode-map (kbd "u") #'vigil-agents-subagents)
(define-key vigil-agents-mode-map (kbd "t") #'vigil-agents-team)
(define-key vigil-agents-mode-map (kbd "o") #'vigil-agents-visit)
(define-key vigil-agents-mode-map (kbd "a") #'vigil-agents-toggle-all)
(define-key vigil-agents-mode-map (kbd "g") #'vigil-agents-refresh)
(define-key vigil-agents-mode-map (kbd "n") #'next-line)
(define-key vigil-agents-mode-map (kbd "p") #'previous-line)

(define-derived-mode vigil-agents-mode special-mode "Vigil agents"
  "Every agent that has reported, and what each is doing.
\\<vigil-agents-mode-map>A session a line, and under it its subagents that worked lately, all on
the one line of time.  The agent at point is shown under the list.

\\[vigil-agents-open] goes into the agent at point: the session, or the subagent alone.
\\[vigil-agents-detail-select] goes to where it is shown, and \\[vigil-agents-toggle-detail] shows it or not.  \\[vigil-agents-cycle-span] draws more time,
or less.  \\[vigil-agents-changes] shows what the session at point is changing now, \\[vigil-agents-subagents] its
subagents, \\[vigil-agents-team] its agents at work together, and \\[vigil-agents-visit] goes to its agent's buffer.
\\[vigil-agents-toggle-all] lists the sessions not heard of lately as well, and \\[vigil-agents-refresh] reads every
one again."
  (vigil-ui-fit #'vigil-agents--render)
  ;; A line of the list is laid out to the window: none is ever wrapped.
  (setq truncate-lines t)
  (setq vigil-agents--detail vigil-agents-detail)
  (add-hook 'post-command-hook #'vigil-agents--detail-sync nil t)
  (add-hook 'kill-buffer-hook #'vigil-agents--stop nil t)
  (add-hook 'kill-buffer-hook #'vigil-agents--detail-close nil t))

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
    (pop-to-buffer-same-window buffer)
    (with-current-buffer buffer
      ;; Drawn again once it shows, laid out to its window.
      (vigil-agents--render)
      (vigil-agents--detail-sync))
    buffer))

(provide 'vigil-agents)
;;; vigil-agents.el ends here
