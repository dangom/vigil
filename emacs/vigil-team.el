;;; vigil-team.el --- A session's agents at work together -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, processes

;;; Commentary:

;; `M-x vigil-team': a session whose agent has subagents out, as one buffer.
;; `M-x vigil' shows one agent; this shows the several that work at once, a
;; line each, and from any of them one key goes into that agent alone.
;;
;; Under each prompt that launched subagents, and under the last prompt:
;; the session's own agent, and then each subagent it launched there, in
;; the order they were launched.  For each:
;;
;;   ▶ at work   it has not reported, and its agent has not gone on without it
;;   ● done      it reported
;;   ✗ failed    the call that launched it failed
;;   ◌ left off  it was waited for, never said it was done, and its agent
;;               has gone on
;;
;; then what kind it is, for how long it has been at work, how many calls it
;; has made, when it worked and at what -- every agent under a prompt drawn
;; on the one line of time, from the prompt to the last thing heard, in the
;; characters a turn's timeline is drawn in -- what it was asked, and what it
;; is doing now; or, done, the first line of what it reported.
;;
;; Beside the list is the agent at point: where it is.  The calls it has
;; going, its last calls, the last first, what it wrote, and what it
;; reported.  It follows point, and is read again as the agents report.
;;
;; RET goes into the agent at point: `M-x vigil', of that one agent alone
;; where it is a subagent (`vigil-status-into'), and of the session at that
;; prompt where it is the session's own.  `^' there comes back up.
;;
;; It is read from the session's reports by its name (vigil-survey.el), as
;; `M-x vigil' is: no agent need be open here, and nothing is asked of one.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vigil-ui)
(require 'vigil-status)

;;;; Options

(defcustom vigil-team-refresh 2
  "Every how many seconds the agents are read again, while they are on show."
  :type 'number :group 'vigil)

(defcustom vigil-team-lane-width 32
  "How many characters wide the line of time each agent is drawn on is.
In a window under 100 columns, two thirds of it."
  :type 'integer :group 'vigil)

(defcustom vigil-team-calls 14
  "How many of an agent's last calls are listed beside the list."
  :type 'integer :group 'vigil)

(defcustom vigil-team-asked-lines 8
  "How many lines of what an agent was asked are shown beside the list.
The rest is one key away: in the agent itself."
  :type 'integer :group 'vigil)

(defcustom vigil-team-detail t
  "Whether the agent at point is shown in a window beside the list."
  :type 'boolean :group 'vigil)

;;;; What its buffer holds

(defvar-local vigil-team--heard nil "When the session's reports last changed, as read.")
(defvar-local vigil-team--timer nil "The timer that reads the agents again.")
(defvar-local vigil-team--detail nil "Whether the agent at point is shown beside.")
(defvar-local vigil-team--detail-shown nil "What the window beside last showed.")
(defvar-local vigil-team--detail-of nil "In the buffer beside: (TURN . AGENT), what it shows.")
(defvar-local vigil-team--detail-named nil
  "In the buffer beside: whether it says which session its agent is of.
Beside the list of every session (vigil-agents.el), where that differs.")

(defconst vigil-team--states
  '((running "▶" vigil-ui-busy "at work")
    (done "●" vigil-ui-good "done")
    (failed "✗" vigil-ui-bad "failed")
    (interrupted "◌" vigil-ui-bad "left off"))
  "How each state is said: (STATE CHARACTER FACE NAME).")

(defun vigil-team--state-said (state)
  "STATE, how an agent stands, as a list says it."
  (let ((said (or (assq state vigil-team--states) (assq 'done vigil-team--states))))
    (propertize (concat (nth 1 said) " " (nth 3 said)) 'face (nth 2 said))))

;;;; The agents

(defun vigil-team--read ()
  "Read this buffer's session again: its turns and its subagents."
  (let ((session vigil-status--session))
    (unless vigil-status--known
      (setq vigil-status--known (make-hash-table :test #'equal)))
    (setq vigil-status--root (ignore-errors (vigil-status--find-root session))
          vigil-status--turns (vigil-status-turns session)
          vigil-status--subagents (vigil-status-subagents session vigil-status--turns)
          vigil-team--heard (vigil-team--heard-now))
    (when vigil-status--root (setq default-directory vigil-status--root))))

(defun vigil-team--heard-now ()
  "When this buffer's session last reported anything, or nil."
  (when-let* ((directory (vigil-survey--directory vigil-status--session))
              (attributes (file-attributes directory)))
    (float-time (file-attribute-modification-time attributes))))

(defun vigil-team--own-calls (turn)
  "The calls of TURN its session's own agent made."
  (seq-remove #'vigil-survey-step-agent (plist-get turn :calls)))

(defun vigil-team--own-state (turn)
  "How the session's own agent stands in TURN: `running' or `done'.
Done once it replied and has made no call since; a turn that is not the
last is over, however it ended."
  (let ((reply (plist-get turn :reply)))
    (if (or (not (eq turn (car (last vigil-status--turns))))
            (and reply
                 (not (cl-some (lambda (call)
                                 (> (vigil-survey-step-time call)
                                    (vigil-survey-step-time reply)))
                               (vigil-team--own-calls turn)))))
        'done
      'running)))

(defun vigil-team--groups ()
  "The turns there are agents to show of, the last first: (TURN . SUBAGENTS).
Every turn that launched subagents, and the last turn whether it did or not."
  (let ((last (car (last vigil-status--turns))) groups)
    (dolist (turn vigil-status--turns)
      (let ((subagents (seq-filter (lambda (subagent)
                                     (eql (plist-get subagent :turn)
                                          (plist-get turn :index)))
                                   vigil-status--subagents)))
        (when (or subagents (eq turn last))
          (push (cons turn subagents) groups))))
    ;; Those launched under no turn that is known: with the first there is.
    (when-let* ((stray (seq-remove (lambda (subagent) (plist-get subagent :turn))
                                   vigil-status--subagents))
                (group (car (last groups))))
      (setcdr group (append stray (cdr group))))
    groups))

(defun vigil-team--span (group)
  "From when to when the agents of GROUP were at work: (START . END).
From its prompt to the last thing heard of any of them; to now, while one
is at work."
  (let* ((turn (car group))
         (start (plist-get turn :start))
         (end (apply #'max (plist-get turn :end)
                     (mapcar (lambda (subagent)
                               (+ (plist-get subagent :start)
                                  (vigil-status--subagent-took subagent)))
                             (cdr group)))))
    (cons start
          (max (+ start 0.001)
               (if (or (eq (vigil-team--own-state turn) 'running)
                       (cl-some (lambda (subagent)
                                  (eq (plist-get subagent :status) 'running))
                                (cdr group)))
                   (max end (float-time))
                 end)))))

(defun vigil-team--lane (from to calls span cells)
  "CALLS, an agent's from FROM to TO, on SPAN's line of time, CELLS characters.
Blank before it began and after it was done; between, what it was doing
when, as a turn's timeline says it."
  (let* ((start (car span))
         (share (/ (- (cdr span) start) (float cells)))
         (a (min (1- cells) (max 0 (floor (/ (- from start) share)))))
         (b (min cells (max (1+ a) (ceiling (/ (- to start) share))))))
    (concat (make-string a ?\s)
            (vigil-status--timeline (list :start (+ start (* a share))
                                          :end (+ start (* b share)))
                                    (- b a) calls)
            (make-string (- cells b) ?\s))))

(defun vigil-team--gist (text)
  "What TEXT, a report or a reply, says first: its first line that is no heading."
  (when (stringp text)
    (or (cl-some (lambda (line)
                   (and (not (string-match-p "\\`[ \t]*\\(?:#\\|```\\|[-=*_]+[ \t]*\\'\\)" line))
                        (vigil-survey--line line)))
                 (split-string text "\n" t))
        (vigil-survey--line text))))

(defun vigil-team--now (calls state done)
  "What an agent that made CALLS and stands as STATE is doing now, in a line.
The calls it has going, or the last it made; or, done, DONE: the first line
of what it said."
  (let ((going (seq-filter #'vigil-status--running-p calls)))
    (cond ((not (eq state 'running))
           (propertize (or (vigil-team--gist done) "") 'face 'vigil-ui-dim))
          (going
           (propertize
            (concat (if (cdr going) (format "%d calls: " (length going)) "")
                    (vigil-survey-step-name (car (last going))) " "
                    (or (vigil-survey-step-text (car (last going))) ""))
            'face 'vigil-ui-busy))
          (calls
           (propertize (concat "after: "
                               (or (vigil-survey-step-text (car (last calls)))
                                   (vigil-survey-step-name (car (last calls)))
                                   ""))
                       'face 'vigil-ui-dim))
          (t ""))))

;;;; Drawing them

(defun vigil-team--columns (width)
  "The columns an agent is listed in, in WIDTH columns of room.
With less than 110, without what it was asked."
  (append '((:title "") (:title "Agent") (:title "For" :right t)
            (:title "Calls" :right t) (:title "When, and at what"))
          (and (>= width 110) '((:title "Asked")))
          '((:title "Now, or reported" :flex t))))

(defun vigil-team--cells (group width)
  "The rows of GROUP, a turn and its subagents, as `vigil-team--columns' has them.
Its session's own agent first, in WIDTH columns of room."
  (let* ((turn (car group))
         (wide (>= width 110))
         (cells (if (>= width 100)
                    vigil-team-lane-width
                  (max 8 (/ (* 2 vigil-team-lane-width) 3))))
         (span (vigil-team--span group))
         (own (vigil-team--own-calls turn))
         (state (vigil-team--own-state turn))
         (ended (if (eq state 'running) (cdr span) (plist-get turn :end))))
    (cons
     (append
      (list (vigil-team--state-said state)
            (propertize "the agent" 'face 'vigil-ui-strong)
            (concat (vigil-status--duration (- ended (car span)))
                    (if (eq state 'running) "…" ""))
            (number-to-string (length own))
            (vigil-team--lane (car span) ended own span cells))
      (and wide (list ""))
      (list (vigil-team--now own state
                             (and (plist-get turn :reply)
                                  (vigil-survey-step-text (plist-get turn :reply))))))
     (mapcar
      (lambda (subagent)
        (let* ((state (plist-get subagent :status))
               (calls (plist-get subagent :calls))
               (from (plist-get subagent :start))
               (took (vigil-status--subagent-took subagent)))
          (append
           (list (vigil-team--state-said state)
                 (propertize (concat "↳ " (or (plist-get subagent :type) "subagent"))
                             'face 'vigil-ui-kind-subagent)
                 (concat (vigil-status--duration took) (if (eq state 'running) "…" ""))
                 (number-to-string (length calls))
                 (vigil-team--lane from (+ from took) calls span cells))
           (and wide (list (vigil-ui-cut (or (plist-get subagent :asked) "")
                                         (max 16 (min 34 (/ width 4))))))
           (list (vigil-team--now calls state (plist-get subagent :report))))))
      (cdr group)))))

(defun vigil-team--line-of (key)
  "Where the line of KEY, (TURN . AGENT), begins in this buffer; or nil."
  (let ((position (point-min)) found)
    (while (and position (not found))
      (if (equal (get-text-property position 'vigil-team-agent) key)
          (setq found position)
        (setq position (next-single-property-change position 'vigil-team-agent))))
    found))

(defun vigil-team--render ()
  "Draw the agents again, keeping point on the one it is on."
  (let* ((inhibit-read-only t)
         (here (get-text-property (point) 'vigil-team-agent))
         (line (line-number-at-pos))
         (starts (mapcar (lambda (window)
                           (cons window (line-number-at-pos (window-start window))))
                         (get-buffer-window-list (current-buffer) nil t)))
         (groups (vigil-team--groups))
         (width (vigil-ui-width))
         (subagents vigil-status--subagents)
         (count (lambda (state)
                  (cl-count state subagents
                            :key (lambda (subagent) (plist-get subagent :status)))))
         (last (car (last vigil-status--turns))))
    (erase-buffer)
    (vigil-ui-begin)
    (setq header-line-format
          (vigil-ui-header
           (propertize "Team" 'face 'vigil-ui-strong)
           (propertize vigil-status--session 'face 'vigil-ui-strong)
           (propertize (format "%d at work"
                               (+ (funcall count 'running)
                                  (if (and last (eq (vigil-team--own-state last) 'running))
                                      1 0)))
                       'face 'vigil-ui-busy)
           (format "%s, %d done" (vigil-ui-plural (length subagents) "subagent")
                   (funcall count 'done))
           (let ((off (+ (funcall count 'failed) (funcall count 'interrupted))))
             (and (> off 0)
                  (propertize (format "%d failed or left off" off) 'face 'vigil-ui-bad)))
           (propertize (format-time-string "%H:%M:%S") 'face 'vigil-ui-dim)))
    (cond
     ((null groups)
      (insert "No prompt of this session has been reported.\n"))
     (t
      (dolist (group groups)
        (let* ((turn (car group))
               (index (plist-get turn :index))
               (span (vigil-team--span group))
               (table (vigil-ui-table (vigil-team--columns width)
                                      (vigil-team--cells group width) width))
               (rows (cdr table)))
          (unless (bobp) (insert "\n"))
          (insert (propertize
                   (concat
                    (propertize (format "Prompt %d" index) 'face 'vigil-ui-heading)
                    (propertize (format "  %s, %s  "
                                        (vigil-status--clock (car span))
                                        (vigil-status--duration (- (cdr span) (car span))))
                                'face 'vigil-ui-dim)
                    (vigil-ui-cut (or (vigil-survey-step-text (plist-get turn :prompt)) "")
                                  (max 20 (- width 30)))
                    "\n")
                   'vigil-team-heading t 'vigil-team-turn index))
          (insert (car table) "\n")
          (dolist (agent (cons nil (cdr group)))
            (insert (propertize (concat (pop rows) "\n")
                                'vigil-team-agent (cons index (plist-get agent :id))
                                'vigil-team-turn index
                                'vigil-status-text
                                (if agent
                                    (plist-get agent :report)
                                  (and (plist-get turn :reply)
                                       (vigil-survey-step-text
                                        (plist-get turn :reply)))))))))
      (insert "\n" (vigil-status--timeline-legend) "\n")
      (unless subagents
        (insert (propertize "  This session has launched no subagent: its agent works alone.\n"
                            'face 'vigil-ui-dim)))
      (insert (propertize "  " 'face 'vigil-ui-dim)
              (propertize "RET" 'face 'vigil-ui-key)
              (propertize " goes into the agent at point, " 'face 'vigil-ui-dim)
              (propertize "v" 'face 'vigil-ui-key)
              (propertize " shows it beside or not, " 'face 'vigil-ui-dim)
              (propertize "s" 'face 'vigil-ui-key)
              (propertize " the session, " 'face 'vigil-ui-dim)
              (propertize "?" 'face 'vigil-ui-key)
              (propertize " the rest.\n" 'face 'vigil-ui-dim))))
    (goto-char (point-min))
    (if-let* ((found (and here (vigil-team--line-of here))))
        (goto-char found)
      (forward-line (1- line)))
    (pcase-dolist (`(,window . ,first) starts)
      (set-window-start window (save-excursion (goto-char (point-min))
                                               (forward-line (1- first))
                                               (point))
                        t)
      (set-window-point window (point)))))

;;;; The agent at point, beside the list

(defun vigil-team--calls-table (calls start)
  "Insert CALLS, one a line, the last first: when from START, how long, and what."
  (let ((calls (reverse calls)))
    (pcase-let ((`(,_ . ,rows)
                 (vigil-ui-table
                  '((:right t) (:right t) () () (:flex t))
                  (mapcar
                   (lambda (call)
                     (list (concat "+" (vigil-status--duration
                                        (max 0 (- (vigil-survey-step-time call) start))))
                           (vigil-status--duration (vigil-status--took call))
                           (symbol-name (vigil-status--kind call))
                           (vigil-status--state-said call)
                           (vigil-status--call-said call)))
                   calls)
                  (vigil-ui-width) 2)))
      (dolist (call calls)
        (insert (propertize (concat (pop rows) "\n")
                            'vigil-status-call (vigil-survey-step-id call)))))))

(defun vigil-team--detail-insert (turn subagent)
  "Insert where an agent is: SUBAGENT, or with none the session's own, in TURN."
  (let* ((width (vigil-ui-width))
         (cells (max 10 (- width 4)))
         (label (lambda (text)
                  (insert (propertize (concat text "\n") 'face 'vigil-ui-dim))))
         (state (if subagent (plist-get subagent :status) (vigil-team--own-state turn)))
         (calls (if subagent (plist-get subagent :calls) (vigil-team--own-calls turn)))
         (start (if subagent (plist-get subagent :start) (plist-get turn :start)))
         (end (cond (subagent (+ start (vigil-status--subagent-took subagent)))
                    ((eq state 'running) (max (plist-get turn :end) (float-time)))
                    (t (plist-get turn :end))))
         (took (concat (vigil-status--duration (- end start))
                       (if (eq state 'running) "…" "")))
         (asked (if subagent
                    (or (when-let* ((launch (plist-get subagent :launch)))
                          (vigil-survey-step-prompt launch))
                        (plist-get subagent :asked))
                  (vigil-survey-step-text (plist-get turn :prompt))))
         (said (if subagent
                   (plist-get subagent :report)
                 (and (plist-get turn :reply)
                      (vigil-survey-step-text (plist-get turn :reply)))))
         (going (seq-filter #'vigil-status--running-p calls))
         (files (and subagent (vigil-status--subagent-files subagent)))
         (report (lambda ()
                   (funcall label (cond (said (if subagent "Reported" "Replied"))
                                        ((eq state 'running)
                                         (if subagent "No report yet" "No reply yet"))
                                        (t "Nothing it said was kept")))
                   (when said
                     (vigil-ui-block (vigil-ui-markdown said) 2 'vigil-ui-dim
                                     'vigil-status-text said)
                     (insert "\n")))))
    (setq header-line-format
          (vigil-ui-header
           (and vigil-team--detail-named
                (propertize vigil-status--session 'face 'vigil-ui-strong))
           (if subagent
               (propertize (concat "↳ " (or (plist-get subagent :type) "subagent"))
                           'face 'vigil-ui-kind-subagent)
             (propertize "The agent" 'face 'vigil-ui-strong))
           (vigil-team--state-said state)
           (vigil-status--clock start)
           took
           (vigil-ui-plural (length calls) "call")
           (format "under prompt %d" (plist-get turn :index))
           (and subagent (plist-get subagent :background) "not waited for")))
    (when calls
      (insert "  " (vigil-status--timeline (list :start start :end (max end (+ start 0.001)))
                                           cells calls)
              "\n"
              (propertize (concat "  0"
                                  (make-string (max 1 (- cells 1 (string-width took))) ?\s)
                                  took "\n\n")
                          'face 'vigil-ui-dim)))
    (funcall label "Asked")
    (let* ((lines (split-string (string-trim (or asked "Not known.")) "\n"))
           (more (- (length lines) vigil-team-asked-lines)))
      (vigil-ui-block (string-join (seq-take lines vigil-team-asked-lines) "\n")
                      2 'vigil-ui-prompt 'vigil-status-text asked)
      (when (> more 0)
        (insert (propertize (format "  … and %s more: RET in the list shows it whole\n"
                                    (vigil-ui-plural more "line"))
                            'face 'vigil-ui-dim))))
    (insert "\n")
    ;; One that is done: what it said, first.
    (unless (eq state 'running) (funcall report))
    (when going
      (funcall label (format "Going now: %s" (vigil-ui-plural (length going) "call")))
      (vigil-team--calls-table going start)
      (insert "\n"))
    (when calls
      (let ((shown (last calls vigil-team-calls)))
        (funcall label
                 (if (< (length shown) (length calls))
                     (format "Its last %d calls of %d, the last first"
                             (length shown) (length calls))
                   (format "Its %s, the last first"
                           (vigil-ui-plural (length calls) "call"))))
        (vigil-team--calls-table shown start)
        (insert "\n")))
    (when files
      (funcall label (format "Wrote %s" (vigil-ui-plural (length files) "file")))
      (dolist (file files)
        (insert (propertize (concat "  " file "\n") 'vigil-status-file file)))
      (insert "\n"))
    (when (eq state 'running) (funcall report))))

(defun vigil-team--detail-render ()
  "Draw the buffer beside the list again: the agent it is of."
  (let ((inhibit-read-only t)
        (turn (cl-find (car vigil-team--detail-of) vigil-status--turns
                       :key (lambda (turn) (plist-get turn :index))))
        (id (cdr vigil-team--detail-of)))
    (erase-buffer)
    (vigil-ui-begin)
    (setq header-line-format nil)
    (if (and turn (or (null id) (vigil-status--subagent id)))
        (vigil-team--detail-insert turn (vigil-status--subagent id))
      (insert (propertize "The agent at point in the list is shown here.\n"
                          'face 'vigil-ui-dim)))
    (goto-char (point-min))))

(defun vigil-team--detail-name ()
  "What the buffer beside this session's team is called."
  (format "*vigil team detail: %s*" vigil-status--session))

(defun vigil-team--detail-draw (key)
  "Draw the agent KEY, (TURN . AGENT), in the buffer beside; and give that."
  (let ((values (mapcar #'symbol-value vigil-status--shared))
        (buffer (get-buffer-create (vigil-team--detail-name))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'vigil-team-detail-mode)
        (vigil-team-detail-mode))
      (cl-mapc #'set vigil-status--shared values)
      (let ((same (equal vigil-team--detail-of key))
            (places (mapcar (lambda (window)
                              (list window (window-start window) (window-point window)))
                            (get-buffer-window-list buffer nil t))))
        (setq vigil-team--detail-of key
              default-directory (or vigil-status--root default-directory))
        (vigil-team--detail-render)
        ;; The same agent, read again: whoever reads it stays where they are.
        (pcase-dolist (`(,window ,start ,point) places)
          (set-window-start window (if same (min start (point-max)) (point-min)))
          (set-window-point window (if same (min point (point-max)) (point-min))))))
    buffer))

(defun vigil-team--detail-sync (&optional again)
  "Show the agent at point beside this buffer, if it is not what is shown.
With AGAIN, even if it is: there is more to say of it."
  (when (and vigil-team--detail (derived-mode-p 'vigil-team-mode))
    (when-let* ((key (get-text-property (point) 'vigil-team-agent))
                ((or again (not (equal key vigil-team--detail-shown)))))
      (setq vigil-team--detail-shown key)
      (vigil-status--detail-window (vigil-team--detail-draw key)))))

(defun vigil-team--detail-close ()
  "Close the window beside this session's team, and its buffer."
  (when-let* ((buffer (get-buffer (vigil-team--detail-name))))
    (dolist (window (get-buffer-window-list buffer nil t))
      (ignore-errors (delete-window window)))
    (kill-buffer buffer))
  (setq vigil-team--detail-shown nil))

;;;; Reading again as they work

(defun vigil-team--tick (buffer)
  "Read the agents of BUFFER again, if it is on show; stop, if it is gone.
Its reports only where there are new ones; and drawn again while any agent
is at work, for how long it has been."
  (if (not (buffer-live-p buffer))
      (cancel-function-timers #'vigil-team--tick)
    (when (get-buffer-window buffer t)
      (with-current-buffer buffer
        (ignore-errors
          (let ((new (not (equal vigil-team--heard (vigil-team--heard-now)))))
            (when new (vigil-team--read))
            (when (or new
                      (cl-some (lambda (subagent)
                                 (eq (plist-get subagent :status) 'running))
                               vigil-status--subagents)
                      (when-let* ((last (car (last vigil-status--turns))))
                        (eq (vigil-team--own-state last) 'running)))
              (vigil-team--render))
            (when new (vigil-team--detail-sync t))))))))

(defun vigil-team--stop ()
  "Stop reading this buffer's agents again."
  (when (timerp vigil-team--timer)
    (cancel-timer vigil-team--timer)
    (setq vigil-team--timer nil)))

;;;; Its commands

(defun vigil-team--at-point ()
  "The agent at point: (TURN . AGENT), AGENT nil for the session's own; or an error."
  (or (get-text-property (point) 'vigil-team-agent)
      (when-let* ((turn (get-text-property (point) 'vigil-team-turn)))
        (cons turn nil))
      (user-error "No agent on this line")))

(defun vigil-team-open ()
  "Go into the agent at point: `M-x vigil', of that agent.
A subagent, alone: what it was asked, its calls and what it reported, in
every view.  The session's own agent: the session, at that prompt."
  (interactive)
  (pcase-let ((`(,turn . ,id) (vigil-team--at-point))
              (session vigil-status--session))
    (if id
        (vigil-status--go session id)
      (with-current-buffer (vigil-status--go session)
        (vigil-status--show 'prompts turn)))))

(defun vigil-team-session ()
  "Show this session: `M-x vigil'."
  (interactive)
  (vigil-status--go vigil-status--session))

(defun vigil-team-subagents ()
  "Show this session's subagents as `M-x vigil' lists them, at the one at point."
  (interactive)
  (let ((id (cdr (get-text-property (point) 'vigil-team-agent))))
    (with-current-buffer (vigil-status--go vigil-status--session)
      (vigil-status--show 'subagents)
      (when id (vigil-status--goto-subagent id)))))

(defun vigil-team-changes ()
  "Show what this session is changing now, followed as it is made."
  (interactive)
  (with-current-buffer (vigil-status--go vigil-status--session)
    (vigil-status-show-changes)))

(defun vigil-team-visit ()
  "Go to the buffer this session's agent is in."
  (interactive)
  (pop-to-buffer (or (vigil-status--agent vigil-status--session)
                     (user-error "%s is not open in this Emacs" vigil-status--session))))

(defun vigil-team-toggle-detail ()
  "Show the agent at point in a window beside the list, or do not."
  (interactive)
  (setq vigil-team--detail (not vigil-team--detail))
  (if vigil-team--detail
      (vigil-team--detail-sync t)
    (vigil-team--detail-close)))

(defun vigil-team-detail-select ()
  "Go to the window beside, where the agent at point is shown."
  (interactive)
  (setq vigil-team--detail t)
  (vigil-team--detail-sync t)
  (when-let* ((window (get-buffer-window (vigil-team--detail-name))))
    (select-window window)))

(defun vigil-team-next-prompt (&optional backward)
  "Go to the first agent under the next prompt; the one before, with BACKWARD."
  (interactive)
  (let ((turn (get-text-property (point) 'vigil-team-turn))
        (position (point)) found)
    (save-excursion
      (while (and (not found) (eq 0 (forward-line (if backward -1 1)))
                  (not (if backward (bobp) (eobp))))
        (when-let* ((key (get-text-property (point) 'vigil-team-agent))
                    ((null (cdr key)))
                    ((not (eql (car key) turn))))
          (setq found (point)))))
    (goto-char (or found position))
    (unless found (message "No more prompts"))))

(defun vigil-team-previous-prompt ()
  "Go to the first agent under the prompt before this one."
  (interactive)
  (vigil-team-next-prompt t))

(defun vigil-team-refresh ()
  "Read the session again, now."
  (interactive)
  (vigil-team--read)
  (vigil-team--render)
  (vigil-team--detail-sync t))

(defun vigil-team-quit ()
  "Leave the team's buffer, and the window beside it."
  (interactive)
  (vigil-team--detail-close)
  (quit-window))

(autoload 'vigil-agents "vigil-agents" "List every agent, and what each is doing." t)

(defvar vigil-team-mode-map (make-sparse-keymap)
  "Keys of a session's team.")

(define-key vigil-team-mode-map (kbd "RET") #'vigil-team-open)
(define-key vigil-team-mode-map (kbd "i") #'vigil-team-open)
(define-key vigil-team-mode-map (kbd "TAB") #'vigil-team-detail-select)
(define-key vigil-team-mode-map (kbd "v") #'vigil-team-toggle-detail)
(define-key vigil-team-mode-map (kbd "s") #'vigil-team-session)
(define-key vigil-team-mode-map (kbd "u") #'vigil-team-subagents)
(define-key vigil-team-mode-map (kbd "l") #'vigil-team-changes)
(define-key vigil-team-mode-map (kbd "o") #'vigil-team-visit)
(define-key vigil-team-mode-map (kbd "w") #'vigil-status-copy)
(define-key vigil-team-mode-map (kbd "O") #'vigil-agents)
(define-key vigil-team-mode-map (kbd "g") #'vigil-team-refresh)
(define-key vigil-team-mode-map (kbd "q") #'vigil-team-quit)
(define-key vigil-team-mode-map (kbd "n") #'next-line)
(define-key vigil-team-mode-map (kbd "p") #'previous-line)
(define-key vigil-team-mode-map (kbd "M-n") #'vigil-team-next-prompt)
(define-key vigil-team-mode-map (kbd "M-p") #'vigil-team-previous-prompt)
(define-key vigil-team-mode-map (kbd "?") #'describe-mode)

(define-derived-mode vigil-team-mode special-mode "Vigil team"
  "A session's agents at work together: its own, and its subagents.
\\<vigil-team-mode-map>Under each prompt that launched subagents, an agent a line: how it stands,
for how long, how many calls, when it worked and at what, what it was asked,
and what it is doing now.  The agent at point is shown beside the list.

\\[vigil-team-open] goes into the agent at point: `M-x vigil' of that agent alone, from
which `^' comes back up.  \\[vigil-team-detail-select] goes to what is beside, and \\[vigil-team-toggle-detail] shows it
or not.  \\[vigil-team-session] shows the session, \\[vigil-team-subagents] its subagents as it lists them, \\[vigil-team-changes] what it is
changing now, and \\[vigil-team-visit] goes to its agent's buffer.  \\[vigil-status-copy] copies what the
agent at point reported.  \\[vigil-team-next-prompt] and \\[vigil-team-previous-prompt] go from prompt to prompt, \\[vigil-agents] lists
every session, and \\[vigil-team-refresh] reads this one again."
  (vigil-ui-fit #'vigil-team--render)
  (setq vigil-team--detail vigil-team-detail)
  (add-hook 'post-command-hook #'vigil-team--detail-sync nil t)
  (add-hook 'kill-buffer-hook #'vigil-team--stop nil t)
  (add-hook 'kill-buffer-hook #'vigil-team--detail-close nil t))

(defvar vigil-team-detail-mode-map (make-sparse-keymap)
  "Keys of the buffer beside a session's team.")

(define-key vigil-team-detail-mode-map (kbd "RET") #'vigil-status-act)
(define-key vigil-team-detail-mode-map (kbd "o") #'vigil-status-visit)
(define-key vigil-team-detail-mode-map (kbd "w") #'vigil-status-copy)
(define-key vigil-team-detail-mode-map (kbd "n") #'next-line)
(define-key vigil-team-detail-mode-map (kbd "p") #'previous-line)

(define-derived-mode vigil-team-detail-mode special-mode "Vigil agent"
  "Where the agent at point in a session's team is.
\\<vigil-team-detail-mode-map>It follows point there.  \\[vigil-status-act] opens the call at point, \\[vigil-status-copy] copies what
the agent was asked or reported, and \\[quit-window] leaves it."
  (vigil-ui-fit #'vigil-team--detail-render))

;;;###autoload
(defun vigil-team (session)
  "Show SESSION's agents at work together: its own, and its subagents.
In an agent's buffer or a session's, that session; elsewhere, or with a
prefix argument, one asked for."
  (interactive (list (vigil-status--read-session current-prefix-arg)))
  (let ((buffer (get-buffer-create (format "*vigil team: %s*" session))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'vigil-team-mode)
        (vigil-team-mode))
      (setq vigil-status--session session)
      (vigil-team--read)
      (vigil-team--stop)
      (setq vigil-team--timer
            (run-with-timer vigil-team-refresh vigil-team-refresh
                            #'vigil-team--tick buffer)))
    (pop-to-buffer buffer)
    ;; Drawn once it shows, so that it is laid out to its window.
    (with-current-buffer buffer
      (vigil-team--render)
      ;; On the first agent at work, or else the first there is.
      (unless (get-text-property (point) 'vigil-team-agent)
        (when-let* ((first (text-property-not-all (point-min) (point-max)
                                                  'vigil-team-agent nil)))
          (goto-char first)
          (vigil-ui-windows-to-point)))
      (vigil-team--detail-sync))
    buffer))

(provide 'vigil-team)
;;; vigil-team.el ends here
