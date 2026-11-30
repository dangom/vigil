;;; vigil-status-views.el --- How `M-x vigil' draws a session -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, processes

;;; Commentary:

;; What `M-x vigil' (vigil-status.el) draws, from what vigil-status-session.el
;; read, laid out with vigil-ui.el:
;;
;; - things said shortly: a duration, a time, how a call went, what a
;;   command was for;
;; - a turn as a timeline;
;; - a context as a bar: how much of it is of each sector (vigil-tokens.el);
;; - the lines of the lists: a prompt, a commit, a changed file;
;; - a command whole: laid out to be read (vigil-command.el), what
;;   shellcheck says of it, what it was for and what it goes by;
;; - a turn in full, and a diff;
;; - a subagent in full: what it was asked, did, changed and reported;
;; - the views: status, prompts, answers, commands, subagents, changes, build,
;;   context.
;;
;; Everything here inserts at point or gives a string: which buffer, and
;; when, is vigil-status.el's to say.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vigil-ui)
(require 'vigil-command)
(require 'vigil-tokens)
(require 'vigil-status-session)

(declare-function vigil-fork-origin-said "vigil-fork")

;;;; Said shortly

(defun vigil-status--duration (seconds)
  "SECONDS in a few characters: 0.4s, 12s, 3m05s, 1h02m."
  (cond ((null seconds) "")
        ((< seconds 10) (format "%.1fs" seconds))
        ((< seconds 60) (format "%ds" (round seconds)))
        ((< seconds 3600) (format "%dm%02ds" (/ (round seconds) 60) (% (round seconds) 60)))
        (t (format "%dh%02dm" (/ (round seconds) 3600) (/ (% (round seconds) 3600) 60)))))

(defun vigil-status--clock (time &optional seconds)
  "TIME as this buffer says it: with the day, if the session began on another.
With SECONDS, to the second."
  (let ((first (plist-get (car vigil-status--turns) :start)))
    (format-time-string
     (concat (if (and first (not (equal (format-time-string "%F" first)
                                        (format-time-string "%F"))))
                 "%b %d " "")
             (if seconds "%H:%M:%S" "%H:%M"))
     time)))

(defun vigil-status--ago (time)
  "How long ago TIME was, in a few characters."
  (concat (vigil-status--duration (max 0 (- (float-time) time))) " ago"))

(defun vigil-status--counts (calls)
  "CALLS in a few words: how many, of which kinds, and how many failed."
  (if (null calls)
      "no calls"
    (let ((kinds '((command . "command") (wrote . "write") (look . "look")
                   (edit . "edit") (read . "read")
                   (subagent . "subagent") (web . "web") (other . "other")))
          (failed (cl-count 'failed calls :key #'vigil-survey-step-status))
          (unended (cl-count-if (lambda (call) (gethash call vigil-status--unended))
                                calls))
          said)
      (pcase-dolist (`(,kind . ,name) kinds)
        (let ((count (cl-count kind calls :key #'vigil-status--kind)))
          (when (> count 0)
            (push (format "%d %s%s" count name
                          (if (or (= count 1) (member name '("web" "other"))) "" "s"))
                  said))))
      (concat (format "%d call%s: " (length calls) (if (= 1 (length calls)) "" "s"))
              (string-join (nreverse said) ", ")
              (if (> failed 0) (format "; %d failed" failed) "")
              (if (> unended 0) (format "; %d reported no end" unended) "")))))

(defun vigil-status--state-said (call)
  "How CALL went, where it did not simply end well: a word or two, or none."
  (cond ((eq (vigil-survey-step-status call) 'failed)
         (propertize "failed" 'face 'vigil-ui-bad))
        ((vigil-status--running-p call) (propertize "running" 'face 'vigil-ui-busy))
        ((gethash call vigil-status--unended)
         (propertize "no end" 'face 'vigil-ui-bad))
        (t "")))

(defun vigil-status--tags-said (tags)
  "TAGS, what a command was for, in a few words: their names."
  (mapconcat (lambda (tag)
               (propertize (or (cdr (assq (car tag) vigil-purpose-names))
                               (symbol-name (car tag)))
                           'face (pcase (car tag)
                                   ((or 'code 'tests 'docs 'write) 'vigil-ui-kind-edit)
                                   ((or 'test 'check) 'vigil-ui-kind-test)
                                   ('look 'vigil-ui-kind-read)
                                   (_ 'default))))
             tags " "))

(defun vigil-status--tally (calls)
  "How many of CALLS, commands, were for each thing, in a few words."
  (let (counts)
    (dolist (call calls)
      (dolist (tag (vigil-status--tags call))
        (cl-incf (alist-get (car tag) counts 0))))
    (mapconcat (lambda (name)
                 (format "%d %s" (alist-get (car name) counts) (cdr name)))
               (seq-filter (lambda (name) (alist-get (car name) counts))
                           vigil-purpose-names)
               "   ")))

(defun vigil-status--call-said (call)
  "What CALL was about, in a line: why, in its agent's words, where it said.
And else the command itself, on one line, laid out and highlighted."
  (let ((said (vigil-survey-step-text call))
        (command (vigil-survey-step-command call)))
    (or (and command
             (equal said (vigil-survey--line command 120))
             vigil-status-tidy
             (ignore-errors (vigil-command-line command)))
        said
        (vigil-survey-step-name call)
        "")))

(defun vigil-status--refs-said (refs)
  "REFS, as git says the branches and tags at a commit, said shortly."
  (if refs
      (string-join
       (mapcar (lambda (ref)
                 (cond ((string-prefix-p "tag: " ref)
                        (propertize (substring ref 5) 'face 'vigil-ui-strong))
                       ((string-prefix-p "HEAD -> " ref) (substring ref 8))
                       (t ref)))
               (seq-remove (lambda (ref) (member ref '("HEAD")))
                           (split-string refs ", " t)))
       " ")
    ""))

(defun vigil-status--live-since ()
  "What the changes shown as changing now are counted from, in a few words."
  (let ((base (plist-get vigil-status--live :base)))
    (cond ((null base) "")
          (vigil-status--of
           (format "since it began, as of %s: by it, or by another at work then"
                   (vigil-status--clock (plist-get base :time))))
          ((eq vigil-status--since 'session)
           (format "since the session began at %s"
                   (vigil-status--clock (plist-get base :time))))
          (t (format "since the last prompt at %s"
                     (vigil-status--clock (plist-get base :time)))))))

;;;; A turn as a timeline

(defconst vigil-status--timeline-kinds
  '((failed "█" vigil-ui-bad "failed")
    (command "█" vigil-ui-kind-command "command")
    (edit "▓" vigil-ui-kind-edit "edit or write")
    (wrote "▓" vigil-ui-kind-edit "write")
    (test "▞" vigil-ui-kind-test "test or check")
    (read "░" vigil-ui-kind-read "read or look")
    (look "░" vigil-ui-kind-read "look")
    (subagent "▚" vigil-ui-kind-subagent "subagent")
    (web "▒" vigil-ui-kind-other "web")
    (other "▒" vigil-ui-kind-other "other")
    (nil "─" vigil-ui-dim "between calls"))
  "How each kind of call is drawn in a timeline: (KIND CHARACTER FACE NAME).
Each has a character of its own as well as a face, to be told apart where a
theme gives two faces one colour.")

(defun vigil-status--timeline-kind (call)
  "What kind CALL is drawn as in a timeline.
A command that wrote is drawn as a write; one that did not and ran tests or
a check, as a test; and else as what it is."
  (let ((kind (vigil-status--kind call)))
    (if (and (eq kind 'command)
             (cl-some (lambda (tag) (memq (car tag) '(test check)))
                      (vigil-status--tags call)))
        'test
      kind)))

(defun vigil-status--timeline (turn cells &optional calls)
  "TURN as a timeline CELLS characters wide: what its agent was doing when.
Each character is an equal share of the turn, drawn as the kind of call
that took most of it, or as between calls where calls took under a third of
it.  A call that failed in a share makes it one that failed; and an edit
made in a share of nothing else makes it an edit's, an edit taking no time
to speak of.  A command after which the files differed is drawn as an edit
is.  A subagent's own calls are not drawn: the call that launched it is,
for as long as the subagent was at work.  With CALLS, those are drawn in
place of the turn's own: a subagent's, for its timeline."
  (let* ((start (plist-get turn :start))
         (end (max (plist-get turn :end) (+ start 0.001)))
         (share (/ (- end start) (float cells)))
         (calls (or calls
                    (seq-filter #'vigil-status--own-p (plist-get turn :calls))))
         (parts nil))
    (dotimes (i cells)
      (let ((from (+ start (* i share)))
            (to (+ start (* (1+ i) share)))
            (sums nil) (failed nil) (edited nil))
        (dolist (call calls)
          (let* ((a (vigil-survey-step-time call))
                 (b (+ a (or (vigil-status--lasted call) 0)))
                 (bad (or (eq (vigil-survey-step-status call) 'failed)
                          (gethash call vigil-status--unended)))
                 (overlap (- (min b to) (max a from))))
            (when (and bad (or (> overlap 0) (and (>= a from) (< a to))))
              (setq failed t))
            (when (and (eq (vigil-survey-step-kind call) 'edit) (>= a from) (< a to))
              (setq edited t))
            (when (> overlap 0)
              (cl-incf (alist-get (vigil-status--timeline-kind call) sums 0) overlap))))
        (let* ((most (car (sort sums (lambda (x y) (> (cdr x) (cdr y))))))
               (kind (cond (failed 'failed)
                           ((and most (>= (cdr most) (/ share 3))) (car most))
                           (edited 'edit)))
               (drawn (or (assq kind vigil-status--timeline-kinds)
                          (assq 'other vigil-status--timeline-kinds))))
          (push (propertize (nth 1 drawn) 'face (nth 2 drawn)) parts))))
    (apply #'concat (nreverse parts))))

(defun vigil-status--timeline-in-list (turn)
  "TURN's timeline as a list has it: as long as the turn was, among the turns.
The longest is `vigil-status-timeline-width' characters, and none is under one."
  (let ((longest (apply #'max 0.001
                        (mapcar (lambda (turn)
                                  (- (plist-get turn :end) (plist-get turn :start)))
                                vigil-status--turns))))
    (vigil-status--timeline
     turn
     (max 1 (round (* vigil-status-timeline-width
                      (/ (- (plist-get turn :end) (plist-get turn :start)) longest)))))))

(defun vigil-status--timeline-legend ()
  "What the characters of a timeline are, in a line."
  (concat
   (propertize "  " 'face 'vigil-ui-dim)
   (mapconcat (pcase-lambda (`(,_ ,character ,face ,name))
                (concat (propertize character 'face face)
                        (propertize (concat " " name) 'face 'vigil-ui-dim)))
              (seq-remove (lambda (kind) (memq (car kind) '(web look wrote)))
                          vigil-status--timeline-kinds)
              "   ")))

;;;; What a context is made of

(defconst vigil-status--sector-looks
  '((system "═" vigil-ui-dim)
    (summary "▞" vigil-ui-busy)
    (prompt "▌" vigil-ui-prompt)
    (reply "▐" vigil-ui-reply)
    (thinking "┄" vigil-ui-dim)
    (read "░" vigil-ui-kind-read)
    (edit "▓" vigil-ui-kind-edit)
    (command "█" vigil-ui-kind-command)
    (outside "▒" vigil-ui-kind-other)
    (subagent "▚" vigil-ui-kind-subagent)
    (harness "▄" vigil-ui-dim)
    (other "▀" vigil-ui-kind-other))
  "How each sector of a context is drawn: (SECTOR CHARACTER FACE).
The sectors are `vigil-tokens-sectors'; a call's is drawn as its kind is in
a timeline.  Each has a character of its own as well as a face.")

(defun vigil-status--sector-mark (sector &optional count)
  "The character SECTOR is drawn as, COUNT times, default once."
  (let ((looks (or (assq sector vigil-status--sector-looks)
                   (assq 'other vigil-status--sector-looks))))
    (propertize (apply #'concat (make-list (or count 1) (nth 1 looks)))
                'face (nth 2 looks))))

(defun vigil-status--sector-name (sector)
  "What SECTOR is called."
  (or (nth 1 (assq sector vigil-tokens-sectors)) (symbol-name sector)))

(defun vigil-status--sectors-bar (sums cells)
  "SUMS, ((SECTOR . TOKENS) ...), as a bar CELLS characters long.
Each sector is as much of the bar as it is of the whole, in SUMS' order; one
that comes to under half a character is not drawn."
  (let ((total (apply #'+ 0.0 (mapcar #'cdr sums))))
    (if (or (<= total 0) (< cells 1))
        ""
      (let* ((shares (mapcar (pcase-lambda (`(,sector . ,tokens))
                               (let ((exact (* cells (/ tokens total))))
                                 (list sector (floor exact) (- exact (floor exact)))))
                             sums))
             (left (- cells (apply #'+ (mapcar #'cadr shares)))))
        ;; What is left of the bar goes to those nearest another character.
        (dolist (share (seq-take (sort (copy-sequence shares)
                                       (lambda (a b) (> (nth 2 a) (nth 2 b))))
                                 left))
          (cl-incf (cadr share)))
        (mapconcat (pcase-lambda (`(,sector ,count ,_))
                     (vigil-status--sector-mark sector count))
                   shares "")))))

(defun vigil-status--sectors-bar-in-list (items most)
  "ITEMS as a bar a list has it: as long as they are big, MOST being the most.
The biggest is `vigil-status-timeline-width' characters."
  (let ((sum (vigil-tokens-sum items)))
    (if (or (<= sum 0) (<= most 0))
        ""
      (vigil-status--sectors-bar
       (vigil-tokens-by-sector items)
       (max 1 (round (* vigil-status-timeline-width (/ sum most))))))))

(defun vigil-status--insert-sectors (sums width &optional under)
  "Insert SUMS, ((SECTOR . TOKENS) ...), a line each, the biggest first.
How it is drawn, how many tokens, how much of the whole, and what it is.
With UNDER, a function of a sector that inserts what is of it, each line is
its sector's own, and that is under it, folded, where nothing is shown
beside the list."
  (let* ((total (apply #'+ 0.0 (mapcar #'cdr sums)))
         (sums (sort (copy-sequence sums) (lambda (a b) (> (cdr a) (cdr b)))))
         (table (vigil-ui-table
                 '((:title "") (:title "Sector") (:title "Tokens" :right t)
                   (:title "Share" :right t) (:title "What" :flex t))
                 (mapcar (pcase-lambda (`(,sector . ,tokens))
                           (list (vigil-status--sector-mark sector)
                                 (vigil-status--sector-name sector)
                                 (vigil-tokens-said tokens)
                                 (let ((share (* 100 (/ tokens (max total 1.0)))))
                                   (if (< share 0.5) "<1%" (format "%d%%" (round share))))
                                 (propertize (or (nth 2 (assq sector vigil-tokens-sectors)) "")
                                             'face 'vigil-ui-dim)))
                         sums)
                 width))
         (lines (cdr table)))
    (insert (car table) "\n")
    (pcase-dolist (`(,sector . ,_) sums)
      (if (null under)
          (insert (pop lines) "\n")
        (insert (propertize (concat (pop lines) "\n")
                            'vigil-status-sector sector 'vigil-status-heading t))
        (unless vigil-status--detail
          (let ((body (point)))
            (funcall under sector)
            (vigil-status--make-fold body (list 'sector sector) t)))))))

(defun vigil-status--file-said (file)
  "FILE as a list names it: from the session's repository, where it is in it."
  (let ((root vigil-status--root))
    (if (and root (file-name-absolute-p file)
             (string-prefix-p (file-name-as-directory (expand-file-name root))
                              (expand-file-name file)))
        (file-relative-name file root)
      (abbreviate-file-name file))))

(defun vigil-status--carried (item &optional share)
  "What ITEM of this session's context has come to, read by each request
since it came in: said, or \"\" where no request has read it.  With SHARE,
that part of it."
  (if-let* ((ledger (plist-get vigil-status--context :ledger))
            (carried (* (or share 1.0) (vigil-tokens-carried ledger item)))
            ((>= carried 0.5)))
      (vigil-tokens-said carried)
    ""))

(defun vigil-status--insert-items (items width &optional turns indent)
  "Insert ITEMS of a context, a line each, as they are given.
How many tokens each is, what that has come to with every request that
read it since, of what sector, when it came in, and what it is.
With TURNS, a hash table of the turn each came in under, that as well.  A
call's line is its call's, and the line of one that read or wrote one file
names the file.  INDENT spaces come before each, default 2."
  (vigil-ui-insert-table
   `((:title "Tokens" :right t) (:title "Carried" :right t) (:title "") (:title "Sector")
     ,@(and turns '((:title "#" :right t)))
     (:title "When") (:title "What" :flex t))
   (mapcar (lambda (item)
             `(,(vigil-tokens-said (vigil-tokens-size item))
               ,(vigil-status--carried item)
               ,(vigil-status--sector-mark (vigil-tokens-item-sector item))
               ,(vigil-status--sector-name (vigil-tokens-item-sector item))
               ,@(and turns
                      (list (if-let* ((index (gethash item turns)))
                                (number-to-string index)
                              "")))
               ,(if (vigil-tokens-item-time item)
                    (vigil-status--clock (vigil-tokens-item-time item))
                  "")
               ,(concat (or (vigil-tokens-item-what item) "")
                        (if (vigil-tokens-item-gone item)
                            (propertize "  since summarized away" 'face 'vigil-ui-dim)
                          ""))))
           items)
   (mapcar (lambda (item)
             (append (and (vigil-tokens-item-name item) (vigil-tokens-item-id item)
                          (list 'vigil-status-call (vigil-tokens-item-id item)))
                     ;; One file: the line names it.  Of several, none.
                     (when-let* ((files (vigil-tokens-item-files item))
                                 ((null (cdr files))))
                       (list 'vigil-status-path (car files)))
                     (when-let* ((index (and turns (gethash item turns))))
                       (list 'vigil-status-turn index))))
           items)
   width indent))

(defun vigil-status--by-file (items)
  "Those of ITEMS that name files, by the file: ((FILE TOKENS . ITEMS) ...).
FILE is as `vigil-status--file-said' says it, so that a file is one however
it was named.  TOKENS is what it came to: a thing that names several files
is counted equally among them, which of them it is most of not being known.
The file that came to most first, and each file's as ITEMS has them."
  (let (files)
    (dolist (item items)
      (when-let* ((names (delete-dups (mapcar #'vigil-status--file-said
                                              (vigil-tokens-item-files item)))))
        (dolist (name names)
          (let ((entry (or (assoc name files)
                           (car (push (list name 0.0) files)))))
            (cl-incf (cadr entry) (/ (vigil-tokens-size item) (length names)))
            (setf (cddr entry) (append (cddr entry) (list item)))))))
    (sort files (lambda (a b) (> (cadr a) (cadr b))))))

(defun vigil-status--insert-files (files width &optional turns indent)
  "Insert FILES, as `vigil-status--by-file' gives them, a line each.
How many tokens the file came to in all, what that has come to with every
request that read it since, how many times, when, and with
TURNS under which prompts.  Each line names its file."
  (vigil-ui-insert-table
   `((:title "Tokens" :right t) (:title "Carried" :right t) (:title "Times" :right t)
     ,@(and turns '((:title "Prompts")))
     (:title "When") (:title "File" :flex t))
   (mapcar
    (pcase-lambda (`(,file ,tokens . ,items))
      (let ((times (delq nil (mapcar #'vigil-tokens-item-time items)))
            (under (and turns
                        (sort (delete-dups (delq nil (mapcar (lambda (item)
                                                               (gethash item turns))
                                                             items)))
                              #'<)))
            (some (lambda (said rest)
                    (concat (string-join said ", ")
                            (if (> rest 0) (format ", and %d more" rest) "")))))
        `(,(vigil-tokens-said tokens)
          ;; Shared among the files a thing names, as its tokens are.
          ,(let ((ledger (plist-get vigil-status--context :ledger)))
             (if ledger
                 (vigil-tokens-said
                  (cl-loop for item in items
                           sum (/ (vigil-tokens-carried ledger item)
                                  (max 1 (length (delete-dups
                                                  (mapcar #'vigil-status--file-said
                                                          (vigil-tokens-item-files item))))))))
               ""))
          ,(number-to-string (length items))
          ,@(and turns
                 (list (funcall some (mapcar #'number-to-string (seq-take under 6))
                                (- (length under) 6))))
          ,(funcall some (mapcar #'vigil-status--clock (seq-take times 3))
                    (- (length times) 3))
          ,file)))
    files)
   (mapcar (pcase-lambda (`(,file ,_ . ,items))
             (append (list 'vigil-status-path file)
                     ;; The prompt it was last read or written under.
                     (when-let* ((index (and turns (gethash (car (last items)) turns))))
                       (list 'vigil-status-turn index))))
           files)
   width indent))

(defun vigil-status--insert-sector (sector items width &optional turns indent)
  "Insert what is of SECTOR among ITEMS, things in a context.
The files it read or wrote, where it names any: each with when, and with
TURNS under which prompts.  Then each thing, the biggest first.  INDENT
spaces come before each line, default 2."
  (let* ((indent (or indent 2))
         (of (seq-filter (lambda (item) (eq (vigil-tokens-item-sector item) sector))
                         items))
         (files (vigil-status--by-file of))
         (label (lambda (text)
                  (insert (propertize (concat (make-string indent ?\s) text "\n")
                                      'face 'vigil-ui-dim)))))
    (when files
      (funcall label (format "By file: %s, the one that came to most first"
                             (vigil-ui-plural (length files) "file")))
      (vigil-status--insert-files files width turns (+ indent 2))
      (funcall label (format "Each: %s, the biggest first"
                             (vigil-ui-plural (length of) "thing"))))
    (vigil-status--insert-items (vigil-status--biggest of (length of)) width turns
                                (+ indent (if files 2 0)))))

(defun vigil-status--context-turns ()
  "The turn each thing in this session's context came in under: a hash table."
  (let ((of (make-hash-table :test #'eq)))
    (pcase-dolist (`(,index ,_ . ,items) (plist-get vigil-status--context :turns))
      (dolist (item items) (puthash item index of)))
    of))

(defun vigil-status--biggest (items count)
  "The COUNT biggest of ITEMS, the biggest first; those of no size left out."
  (seq-take (sort (seq-filter (lambda (item) (>= (vigil-tokens-size item) 0.5)) items)
                  (lambda (a b) (> (vigil-tokens-size a) (vigil-tokens-size b))))
            count))

(defun vigil-status--summary-said (summary)
  "SUMMARY, one time a conversation was summarized, in a few words."
  (format "summarized at %s, from %s to %s"
          (if (plist-get summary :time) (vigil-status--clock (plist-get summary :time)) "?")
          (vigil-tokens-said (or (plist-get summary :before) 0))
          (if (plist-get summary :after)
              (vigil-tokens-said (plist-get summary :after))
            "what the next request will say")))

;;;; The lines of a list

(defun vigil-status--turn-columns (width)
  "The columns a prompt is listed in, in WIDTH columns of room.
With less than 110, the prompt and its timeline alone."
  (append '((:title "#" :right t) (:title "When") (:title "Took" :right t)
            (:title "Timeline") (:title "Prompt" :flex t))
          (and (>= width 110)
               '((:title "Calls" :right t) (:title "Files" :right t) (:title "Lines")))))

(defun vigil-status--turn-after (turn)
  "What changed after TURN's prompt, in two cells: how many files, and lines."
  (let ((after (nth 2 (vigil-status--built-after turn))))
    (list (if after (number-to-string (length after)) "")
          (if after
              (pcase-let ((`(,_ ,_ ,_ ,added ,removed) (vigil-review--totals after)))
                (vigil-ui-lines-changed added removed))
            ""))))

(defun vigil-status--calls-cell (turn)
  "How many calls TURN made, and how many of them failed, in a cell."
  (let* ((calls (plist-get turn :calls))
         (failed (cl-count-if (lambda (call)
                                (or (eq (vigil-survey-step-status call) 'failed)
                                    (gethash call vigil-status--unended)))
                              calls)))
    (concat (number-to-string (length calls))
            (if (> failed 0)
                (propertize (format " (%d failed)" failed) 'face 'vigil-ui-bad)
              ""))))

(defun vigil-status--took-cell (turn)
  "How long TURN took, in a cell: so far, where it has no reply."
  (concat (vigil-status--duration (- (plist-get turn :end) (plist-get turn :start)))
          (if (plist-get turn :reply) "" "…")))

(defun vigil-status--turn-cells (turn width)
  "What TURN says in each of the columns `vigil-status--turn-columns' gives WIDTH."
  (append
   (list (propertize (number-to-string (plist-get turn :index)) 'face 'vigil-ui-strong)
         (vigil-status--clock (plist-get turn :start))
         (vigil-status--took-cell turn)
         (vigil-status--timeline-in-list turn)
         (or (vigil-survey-step-text (plist-get turn :prompt)) ""))
   (and (>= width 110)
        (cons (vigil-status--calls-cell turn) (vigil-status--turn-after turn)))))

(defun vigil-status--turn-properties (turn)
  "The text properties the line TURN is listed on has."
  (list 'vigil-status-turn (plist-get turn :index)
        'vigil-status-heading t
        'vigil-status-text (vigil-survey-step-text (plist-get turn :prompt))))

(defconst vigil-status--commit-columns
  '((:title "When") (:title "Commit") (:title "Subject" :flex t) (:title "At")
    (:title "Changelog"))
  "The columns a commit is listed in.")

(defun vigil-status--commit-cells (commit)
  "What COMMIT says in each of `vigil-status--commit-columns'."
  (list (vigil-status--clock (plist-get commit :time))
        (propertize (substring (plist-get commit :hash) 0 7) 'face 'vigil-status-commit)
        (plist-get commit :subject)
        (vigil-status--refs-said (plist-get commit :refs))
        (propertize (string-join (plist-get commit :versions) " ") 'face 'vigil-ui-good)))

(defun vigil-status--changes-columns ()
  "The columns a changed file is listed in."
  '((:title "File" :flex t) (:title "Lines") (:title "Changed" :right t)))

(defun vigil-status--change-cells (change)
  "What CHANGE, a file that differs, says in each column of the list of them."
  (let* ((mark (vigil-review--mark (plist-get change :status)))
         (time (vigil-status--file-time (plist-get change :file))))
    ;; Its mark and its name are one: no column's width apart.
    (list (concat (propertize (car mark) 'face (cdr mark)) " " (plist-get change :file))
          (if (plist-get change :added)
              (vigil-ui-lines-changed (plist-get change :added) (plist-get change :removed))
            (propertize "not text" 'face 'vigil-ui-dim))
          (if time (vigil-status--ago time) ""))))

;;;; What is under a line, folded

(defun vigil-status--folded-before (key default)
  "Whether the fold KEY names was folded when this buffer was last drawn.
DEFAULT where it was not there then."
  (let ((known (assoc key vigil-status--folds)))
    (if known (cdr known) default)))

(defun vigil-status--note-folds ()
  "Remember which folds of this buffer are folded, to draw them so again."
  (dolist (fold (vigil-ui-folds))
    (when-let* ((key (overlay-get fold 'vigil-status-key)))
      (setf (alist-get key vigil-status--folds nil nil #'equal)
            (vigil-ui-folded-p fold)))))

(defun vigil-status--make-fold (body key folded)
  "Fold what was inserted from BODY to point, under the line before BODY.
KEY names it, to remember how it was left; FOLDED is how it is to begin."
  (when (> (point) body)
    (overlay-put (vigil-ui-fold-mark
                  (vigil-ui-fold-make (1- body) (1- (point))
                                           (count-lines body (point)) 'turn
                                           (vigil-status--folded-before key folded)))
                 'vigil-status-key key)))

;;;; A command, whole

(defvar vigil-status--shellchecked (make-hash-table :test #'equal)
  "What shellcheck said of each command, by its text.")

(defun vigil-status-shellcheck-notes (command)
  "What shellcheck says of COMMAND, a shell command as text.
Each (LINE COLUMN LEVEL MESSAGE CODE), of the command as it was given; nil
where it says nothing, or is not there to ask."
  (when-let* (((stringp command))
              (program (and vigil-status-shellcheck
                            (executable-find vigil-status-shellcheck))))
    (vigil-command-remember
     vigil-status--shellchecked command
     (lambda ()
       (with-temp-buffer
         (insert command)
         (let ((default-directory temporary-file-directory)
               (coding-system-for-read 'utf-8)
               (coding-system-for-write 'utf-8)
               found)
           (ignore-errors
             (call-process-region (point-min) (point-max) program t '(t nil) nil
                                  "-s" "bash" "-f" "gcc" "-S"
                                  vigil-status-shellcheck-level "-"))
           (goto-char (point-min))
           (while (re-search-forward
                   "^-:\\([0-9]+\\):\\([0-9]+\\): \\([a-z]+\\): \\(.*?\\)\\(?: \\[\\(SC[0-9]+\\)\\]\\)?$"
                   nil t)
             (push (list (string-to-number (match-string 1))
                         (string-to-number (match-string 2))
                         (match-string 3) (match-string 4) (match-string 5))
                   found))
           (nreverse found)))))))

(defun vigil-status--insert-code (text indent &rest properties)
  "Insert TEXT, code, INDENT spaces in: as it is, each line hanging if it wraps.
The spaces are not in the buffer.  PROPERTIES are text properties it has."
  (let ((start (point)))
    (insert (string-trim-right text) "\n")
    (add-text-properties start (point)
                         (append (list 'line-prefix (make-string indent ?\s)
                                       'wrap-prefix (make-string (+ indent 4) ?\s))
                                 properties))))

(defun vigil-status--insert-command (command id)
  "Insert COMMAND, the command of the call ID, whole and to be read.
Laid out and highlighted where it can be, the programs inside it under it,
and what shellcheck says of it after."
  (let ((tidy (and vigil-status-tidy (ignore-errors (vigil-command-tidy command))))
        (properties (list 'vigil-status-call id 'vigil-status-text command)))
    (apply #'vigil-status--insert-code
           (if tidy
               (plist-get tidy :shell)
             (propertize command 'face 'vigil-ui-code))
           2 properties)
    (pcase-dolist (`(,label . ,text) (plist-get tidy :blocks))
      (insert "\n")
      (apply #'vigil-status--insert-code label 2 properties)
      (apply #'vigil-status--insert-code text 4 properties))
    (when-let* ((notes (vigil-status-shellcheck-notes command)))
      (insert "\n" (propertize "shellcheck, of the command as it was given\n"
                               'face 'vigil-ui-dim))
      (pcase-let ((`(,_ . ,lines)
                   (vigil-ui-table
                    '((:right t) () (:flex t) ())
                    (mapcar (pcase-lambda (`(,line ,column ,level ,message ,code))
                              (list (format "%d:%d" line column)
                                    (propertize level 'face
                                                (if (equal level "error")
                                                    'vigil-ui-bad 'vigil-ui-busy))
                                    message
                                    (propertize (or code "") 'face 'vigil-ui-dim)))
                            notes)
                    (vigil-ui-width))))
        (dolist (line lines) (insert line "\n"))))
    (insert "\n")))

(defun vigil-status--insert-purpose (call)
  "Insert what the command CALL was for, and what it goes by.
Each thing it was for with why; the programs it runs and where they are;
and of each Python program inside it, what it imports, writes, reads and
runs."
  (let* ((command (vigil-survey-step-command call))
         (width (vigil-ui-width))
         (rows (lambda (rows)
                 (pcase-let ((`(,_ . ,lines)
                              (vigil-ui-table '(() (:flex t)) rows width)))
                   (dolist (line lines) (insert line "\n"))))))
    (insert (propertize "What it was for\n" 'face 'vigil-ui-dim))
    (funcall rows (mapcar (lambda (tag)
                            (list (vigil-status--tags-said (list tag)) (cdr tag)))
                          (vigil-status--tags call t)))
    (when-let* ((programs (ignore-errors
                            (vigil-purpose-programs command vigil-status--root))))
      (insert "\n" (propertize "Programs, where each is now\n" 'face 'vigil-ui-dim))
      (funcall rows (mapcar (lambda (program)
                              (list (car program) (abbreviate-file-name (cdr program))))
                            programs)))
    (pcase-dolist (`(,label . ,code) (ignore-errors (vigil-purpose-scripts command)))
      (when-let* ((scan (vigil-purpose-python code)))
        (insert "\n" (propertize (format "Python: %s\n" label) 'face 'vigil-ui-dim))
        (if (plist-get scan :error)
            (insert "  " (propertize (format "does not parse: %s" (plist-get scan :error))
                                     'face 'vigil-ui-bad)
                    "\n")
          (let ((said (lambda (key) (and (plist-get scan key)
                                         (string-join (plist-get scan key) ", ")))))
            (vigil-ui-sheet
             `(("imports" . ,(let ((standard (funcall said :standard))
                                   (others (funcall said :others)))
                               (and (or standard others)
                                    (concat (or others "")
                                            (if (and others standard) "; " "")
                                            (if standard
                                                (propertize
                                                 (concat standard ", of Python's own")
                                                 'face 'vigil-ui-dim)
                                              "")))))
               ("writes" . ,(funcall said :writes))
               ("reads" . ,(funcall said :reads))
               ("runs" . ,(funcall said :runs))
               ("asserts" . ,(and (> (plist-get scan :asserts) 0)
                                  (number-to-string (plist-get scan :asserts))))
               ("defines" . ,(and (> (plist-get scan :defines) 0)
                                  (vigil-ui-plural (plist-get scan :defines)
                                                   "function or class"
                                                   "functions and classes"))))
             2)))))
    (insert "\n")))

;;;; A turn in full, and a diff

(defun vigil-status--insert-turn (turn indent)
  "Insert what TURN's prompt led to: the prompt, its calls and the reply.
The name of each part INDENT spaces in, and the part two more."
  (let* ((prompt (plist-get turn :prompt))
         (reply (plist-get turn :reply))
         (calls (plist-get turn :calls))
         (index (plist-get turn :index))
         (start (plist-get turn :start))
         (label (lambda (text)
                  (insert (propertize (concat (make-string indent ?\s) text "\n")
                                      'face 'vigil-ui-dim)))))
    (funcall label "Prompt")
    (vigil-ui-block (vigil-survey-step-text prompt) (+ indent 2) 'vigil-ui-prompt
                    'vigil-status-turn index
                    'vigil-status-text (vigil-survey-step-text prompt))
    (when calls
      (funcall label (vigil-status--counts calls))
      (pcase-let ((`(,_ . ,rows)
                   (vigil-ui-table
                    '((:right t) (:right t) () () (:flex t))
                    (mapcar
                     (lambda (call)
                       (list (concat "+" (vigil-status--duration
                                          (max 0 (- (vigil-survey-step-time call) start))))
                             (vigil-status--duration (vigil-status--lasted call))
                             (concat (if (vigil-status--own-p call) "" "↳")
                                     (symbol-name (vigil-status--kind call)))
                             (vigil-status--state-said call)
                             (vigil-status--call-said call)))
                     calls)
                    (vigil-ui-width) (+ indent 2))))
        (dolist (call calls)
          (insert (propertize (concat (pop rows) "\n")
                              'vigil-status-call (vigil-survey-step-id call)
                              'vigil-status-turn index)))))
    (funcall label (if reply "Reply" "No reply yet"))
    (when reply
      (vigil-ui-block (vigil-ui-markdown (vigil-survey-step-text reply)) (+ indent 2)
                      'vigil-ui-dim
                      'vigil-status-turn index
                      'vigil-status-text (vigil-survey-step-text reply)))))

(defun vigil-status--insert-diff (file lines)
  "Insert LINES, the diff of FILE as git prints it, without its preamble.
Each line knows its file and which line of it it is."
  (let ((line nil) (count 0))
    (dolist (text lines)
      (cond
       ((string-match "\\`@@ -[0-9,]+ \\+\\([0-9]+\\)" text)
        (setq line (string-to-number (match-string 1 text)))
        (insert (propertize (concat "    " text "\n")
                            'face 'diff-hunk-header
                            'vigil-status-file file 'vigil-status-line line
                            'vigil-status-diff count)))
       ((null line))                     ; the preamble: which file, which blobs
       ((string-prefix-p "\\" text))
       (t
        (let ((removed (string-prefix-p "-" text)))
          (insert (propertize (concat "    " text "\n")
                              'face (cond ((string-prefix-p "+" text) 'diff-added)
                                          (removed 'diff-removed)
                                          (t 'diff-context))
                              'wrap-prefix "      "
                              'vigil-status-file file 'vigil-status-line line
                              'vigil-status-diff count))
          (unless removed (setq line (1+ line))))))
      (setq count (1+ count)))))

;;;; The views

(defun vigil-status--insert-status ()
  "Insert the status view: the session in short."
  (let* ((turns vigil-status--turns)
         (calls (apply #'append (mapcar (lambda (turn) (plist-get turn :calls)) turns)))
         (commands (seq-filter (lambda (call)
                                 (memq (vigil-status--kind call) '(command wrote)))
                               calls))
         (running (seq-filter #'vigil-status--running-p calls))
         (objective (and (not vigil-status--of)
                         (vigil-survey-objective vigil-status--session)))
         (of (vigil-status--subagent vigil-status--of))
         (subagents (vigil-status--listed-subagents))
         (changes (plist-get vigil-status--built :changes))
         (now (plist-get vigil-status--live :changes))
         (width (vigil-ui-width)))
    (if (null turns)
        (insert (if vigil-status--of
                    "Nothing is kept of this subagent: its reports are gone.\n"
                  "No prompt of this session has been reported.\n"))
      (vigil-ui-sheet
       `(("Subagent" . ,(and of
                             (concat
                              (propertize (or (plist-get of :type) "?")
                                          'face 'vigil-ui-kind-subagent)
                              " of " vigil-status--session
                              (if (plist-get of :turn)
                                  (format ", launched under its prompt %d" (plist-get of :turn))
                                "")
                              (if (plist-get of :background) ", not waited for" "")
                              "   " (propertize "^" 'face 'vigil-ui-key)
                              (propertize " goes up to it" 'face 'vigil-ui-dim))))
         ("Asked" . ,(and of (plist-get of :asked)))
         ("Stands" . ,(and of
                           (pcase (plist-get of :status)
                             ('running (propertize "at work" 'face 'vigil-ui-busy))
                             ('failed (propertize "failed" 'face 'vigil-ui-bad))
                             ('interrupted (propertize "left off" 'face 'vigil-ui-bad))
                             (_ (propertize "done" 'face 'vigil-ui-good)))))
         ("Began" . ,(format "%s, %s"
                             (vigil-status--clock (plist-get (car turns) :start))
                             (vigil-status--ago (plist-get (car turns) :start))))
         ("Took" . ,(and of (vigil-status--took-cell (car turns))))
         ("Prompts" . ,(and (not of)
                            (format "%d, the last at %s" (length turns)
                                    (vigil-status--clock
                                     (plist-get (car (last turns)) :start)))))
         ("Calls" . ,(replace-regexp-in-string "\\`\\([0-9]+\\) calls?: " "\\1: "
                                               (vigil-status--counts calls)))
         ("Commands" . ,(and commands
                             (format "%s in all"
                                     (vigil-status--duration
                                      (apply #'+ (mapcar (lambda (call)
                                                           (or (vigil-status--took call) 0))
                                                         commands))))))
         ("Running" . ,(and running
                            (propertize
                             (format "%s: %s" (vigil-ui-plural (length running) "call")
                                     (vigil-ui-cut
                                      (or (vigil-survey-step-text (car (last running))) "")
                                      (- width 30)))
                             'face 'vigil-ui-busy)))
         ("Subagents" . ,(and subagents
                              (concat
                               (format "%d, %d running" (length subagents)
                                       (cl-count 'running subagents
                                                 :key (lambda (s) (plist-get s :status))))
                               "   " (propertize "u" 'face 'vigil-ui-key)
                               (propertize " lists them, " 'face 'vigil-ui-dim)
                               (propertize "U" 'face 'vigil-ui-key)
                               (propertize " shows them at work together"
                                           'face 'vigil-ui-dim))))
         ("Context" . ,(when-let* ((ledger (plist-get vigil-status--context :ledger)))
                         (concat
                          (format "%s tokens" (vigil-tokens-said (vigil-tokens-now ledger)))
                          "   " (propertize "x" 'face 'vigil-ui-key)
                          (propertize " says of what" 'face 'vigil-ui-dim))))
         ("Working on" . ,(and objective
                               (format "%s  (%d of %d done)" (plist-get objective :text)
                                       (plist-get objective :done)
                                       (plist-get objective :total))))
         ("Built" . ,(cond ((null vigil-status--root) "It works in no repository.")
                           ((null vigil-status--built)
                            "No snapshot is kept of it: see `vigil snapshots on'.")
                           (t (vigil-review-changes-said changes))))))
      (when now
        (vigil-ui-heading "Changing now" (vigil-status--live-since) "l")
        (vigil-ui-insert-table
         (vigil-status--changes-columns)
         (mapcar #'vigil-status--change-cells (seq-take now 8))
         (mapcar (lambda (change) (list 'vigil-status-file (plist-get change :file)))
                 (seq-take now 8))
         width)
        (when (> (length now) 8)
          (insert (propertize (format "  and %d more\n" (- (length now) 8))
                              'face 'vigil-ui-dim))))
      (let ((recent (reverse (last turns vigil-status-recent))))
        (if of
            (vigil-ui-heading "What it was asked, and did" nil "P")
          (vigil-ui-heading "Recent prompts"
                            (format "%d of %d, the last first" (length recent)
                                    (length turns))
                            "P"))
        (vigil-ui-insert-table (vigil-status--turn-columns width)
                               (mapcar (lambda (turn) (vigil-status--turn-cells turn width))
                                       recent)
                               (mapcar #'vigil-status--turn-properties recent)
                               width))
      (when vigil-status--root
        (vigil-ui-heading "Commits since it began"
                          (format "%d, the last first" (length vigil-status--commits))
                          "b")
        (if vigil-status--commits
            (let ((commits (reverse (last vigil-status--commits 8))))
              (vigil-ui-insert-table
               vigil-status--commit-columns
               (mapcar #'vigil-status--commit-cells commits)
               (mapcar (lambda (commit)
                         (list 'vigil-status-commit (plist-get commit :hash)))
                       commits)
               width))
          (insert (propertize "  None.\n" 'face 'vigil-ui-dim)))))))

(defun vigil-status--insert-prompts ()
  "Insert the prompts view: each prompt, when, and what its agent did when.
What each led to is beside the list, with the detail; else under its line."
  (let* ((turns (reverse vigil-status--turns)) ; the last first
         (width (vigil-ui-width))
         (table (vigil-ui-table (vigil-status--turn-columns width)
                                (mapcar (lambda (turn) (vigil-status--turn-cells turn width))
                                        turns)
                                width))
         (lines (cdr table))
         (last (car turns)))
    (if (null turns)
        (insert "No prompt of this session has been reported.\n")
      (insert (car table) "\n"))
    (dolist (turn turns)
      (insert (apply #'propertize (concat (pop lines) "\n")
                     (vigil-status--turn-properties turn)))
      (unless vigil-status--detail
        (let ((body (point)))
          (vigil-status--insert-turn turn 4)
          (insert "\n")
          ;; Every turn but the last begins folded: the list is the prompts.
          (vigil-status--make-fold body (list 'prompts (plist-get turn :index))
                                   (not (eq turn last))))))
    (when turns
      (insert "\n" (vigil-status--timeline-legend) "\n"))))

(defun vigil-status--insert-answers ()
  "Insert the answers view: the replies alone.
Each beside the list, with the detail; else under its line."
  (let* ((turns (seq-filter (lambda (turn)
                              (and (plist-get turn :reply)
                                   (vigil-survey-step-text (plist-get turn :reply))))
                            ;; The last first.
                            (reverse vigil-status--turns)))
         (without (- (length vigil-status--turns) (length turns)))
         (width (vigil-ui-width))
         (table (vigil-ui-table
                 '((:title "#" :right t) (:title "When") (:title "In answer to" :flex t))
                 (mapcar (lambda (turn)
                           (list (propertize (number-to-string (plist-get turn :index))
                                             'face 'vigil-ui-strong)
                                 (vigil-status--clock
                                  (vigil-survey-step-time (plist-get turn :reply)))
                                 (or (vigil-survey-step-text (plist-get turn :prompt)) "")))
                         turns)
                 width))
         (lines (cdr table)))
    (when turns (insert (car table) "\n"))
    (dolist (turn turns)
      (let ((text (vigil-survey-step-text (plist-get turn :reply)))
            (index (plist-get turn :index)))
        (insert (propertize (concat (pop lines) "\n")
                            'vigil-status-turn index
                            'vigil-status-heading t
                            'vigil-status-text text))
        (unless vigil-status--detail
          (let ((body (point)))
            (vigil-ui-block (vigil-ui-markdown text) 4 'vigil-ui-dim
                            'vigil-status-turn index
                            'vigil-status-text text)
            (insert "\n")
            (vigil-status--make-fold body (list 'answers index) nil)))))
    (insert (if vigil-status--detail "\n" "")
            (propertize
             (concat (if (> without 0)
                         (format "%s no reply yet.  "
                                 (if (= without 1) "1 prompt has"
                                   (format "%d prompts have" without)))
                       "")
                     "Only the reply that ended each turn is kept, not what the agent said between calls.\n")
             'face 'vigil-ui-dim))))

(defun vigil-status--insert-commands ()
  "Insert the commands view: every command, when, and for how long.
Those that only looked are left out unless asked for."
  (let (rows (total 0) (looks 0))
    (dolist (turn vigil-status--turns)
      (dolist (call (plist-get turn :calls))
        (when (eq (vigil-survey-step-kind call) 'command)
          (if (and (eq (vigil-status--kind call) 'look) (not vigil-status--looks))
              (cl-incf looks)
            (when (eq (vigil-status--kind call) 'look) (cl-incf looks))
            (push (cons turn call) rows)
            (cl-incf total (or (vigil-status--took call) 0))))))
    ;; As they were pushed: the last first.
    (when vigil-status--by-duration
      (setq rows (sort rows (lambda (a b)
                              (> (or (vigil-status--took (cdr a)) 0)
                                 (or (vigil-status--took (cdr b)) 0))))))
    (let ((failed (cl-count 'failed rows
                            :key (lambda (row) (vigil-survey-step-status (cdr row)))))
          (unended (cl-count-if (lambda (row) (gethash (cdr row) vigil-status--unended))
                                rows)))
      (vigil-ui-sheet
       `(("Commands" . ,(format "%d, %s in all" (length rows)
                                (vigil-status--duration total)))
         ("For" . ,(and rows (vigil-status--tally (mapcar #'cdr rows))))
         ("Looks" . ,(and (> looks 0)
                          (concat (format (if vigil-status--looks
                                              "%d of them only looked"
                                            "%d more only looked, and are left out")
                                          looks)
                                  "   " (propertize "L" 'face 'vigil-ui-key)
                                  (propertize (if vigil-status--looks
                                                  " leaves them out" " lists them")
                                              'face 'vigil-ui-dim))))
         ("Failed" . ,(and (> failed 0) (propertize (number-to-string failed)
                                                    'face 'vigil-ui-bad)))
         ("No end" . ,(and (> unended 0)
                           (format "%d ended without saying how: they failed before vigil listened for that"
                                   unended)))
         ("Order" . ,(concat (if vigil-status--by-duration
                                 "the longest first" "the last first")
                             "   " (propertize "D" 'face 'vigil-ui-key)
                             (propertize " changes it" 'face 'vigil-ui-dim))))))
    (insert "\n")
    (vigil-ui-insert-table
     '((:title "#" :right t) (:title "When") (:title "Took" :right t) (:title "For")
       (:title "") (:title "By") (:title "Command" :flex t))
     (mapcar (pcase-lambda (`(,turn . ,call))
               (list (number-to-string (plist-get turn :index))
                     (vigil-status--clock (vigil-survey-step-time call))
                     (vigil-status--duration (vigil-status--took call))
                     (vigil-status--tags-said (vigil-status--tags call))
                     (vigil-status--state-said call)
                     (vigil-status--by-said call)
                     (vigil-status--call-said call)))
             rows)
     (mapcar (pcase-lambda (`(,turn . ,call))
               (list 'vigil-status-call (vigil-survey-step-id call)
                     'vigil-status-turn (plist-get turn :index)))
             rows))))

(defun vigil-status--insert-changes ()
  "Insert the changes view: the files changing now, and what is changing."
  (let* ((live vigil-status--live)
         (changes (plist-get live :changes))
         (width (vigil-ui-width)))
    (cond
     ((null vigil-status--root)
      (insert "This session works in no repository.\n"))
     ((null live)
      (insert "No snapshot is kept of this session, so there is nothing to count changes from.\n"
              (propertize "`vigil snapshots on', or `vigil setup', keeps them from the next prompt.\n"
                          'face 'vigil-ui-dim)))
     (t
      (vigil-ui-sheet
       `(("Counted" . ,(concat (vigil-status--live-since) "   "
                               (propertize "T" 'face 'vigil-ui-key)
                               (propertize (if (eq vigil-status--since 'session)
                                               " counts from the last prompt"
                                             " counts from the session's beginning")
                                           'face 'vigil-ui-dim)))
         ("Changed" . ,(vigil-review-changes-said changes))
         ("As of" . ,(concat (vigil-status--clock (plist-get live :time) t)
                             (propertize ", read again whenever the agent reports"
                                         'face 'vigil-ui-dim)))
         ("Following" . ,(concat (if vigil-status--follow
                                     "the last change, as it is made"
                                   "nothing: the buffer stays where you leave it")
                                 "   " (propertize "F" 'face 'vigil-ui-key)
                                 (propertize (if vigil-status--follow " stops" " follows")
                                             'face 'vigil-ui-dim)))))
      (when changes
        (insert "\n")
        (vigil-ui-insert-table
         (vigil-status--changes-columns)
         (mapcar #'vigil-status--change-cells changes)
         (mapcar (lambda (change)
                   (list 'vigil-status-file (plist-get change :file)
                         ;; With the detail, a file's line here is the file's.
                         'vigil-status-heading vigil-status--detail))
                 changes)
         width))
      (when (and changes (not vigil-status--detail)) (insert "\n"))
      (dolist (change (and (not vigil-status--detail)
                           (seq-take changes vigil-status-live-files)))
        (let* ((file (plist-get change :file))
               (mark (vigil-review--mark (plist-get change :status)))
               (time (vigil-status--file-time file)))
          ;; No line between one file and the next: folded, they are a list.
          (insert (propertize
                   (concat "  " (propertize (car mark) 'face (cdr mark)) " "
                           (propertize file 'face 'vigil-ui-heading)
                           "  " (vigil-ui-lines-changed (plist-get change :added)
                                                        (plist-get change :removed))
                           (if time
                               (propertize (concat "  " (vigil-status--ago time))
                                           'face 'vigil-ui-dim)
                             "")
                           "\n")
                   'vigil-status-file file 'vigil-status-heading t))
          (let ((body (point)))
            (vigil-status--insert-diff file (gethash file (plist-get live :diffs)))
            ;; A diff that shows is set off from the file after it.
            (insert "\n")
            ;; The one last written shows; the rest wait to be opened.
            (vigil-status--make-fold body (list 'changes file)
                                     (not (equal file (plist-get live :latest)))))))
      (when (and (not vigil-status--detail)
                 (> (length changes) vigil-status-live-files))
        (insert "\n" (propertize (format "%d more files changed, and are not laid out.\n"
                                         (- (length changes) vigil-status-live-files))
                                 'face 'vigil-ui-dim)))))))

(defun vigil-status--insert-build ()
  "Insert the build view: prompts and commits by when, the last first."
  (let* ((events (sort (append
                        (mapcar (lambda (turn) (cons (plist-get turn :start) turn))
                                vigil-status--turns)
                        (mapcar (lambda (commit) (cons (plist-get commit :time) commit))
                                vigil-status--commits))
                       ;; The last first.
                       (lambda (a b) (> (car a) (car b)))))
         (events (mapcar #'cdr events)))
    (cond
     ((null vigil-status--root)
      (insert (propertize "This session works in no repository: there are no commits to set its prompts against.\n\n"
                          'face 'vigil-ui-dim)))
     ((null vigil-status--commits)
      (insert (propertize "No commit has been made since it began.\n\n"
                          'face 'vigil-ui-dim))))
    (vigil-ui-insert-table
     '((:title "When") (:title "#" :right t) (:title "Prompt, or commit" :flex t)
       (:title "Files" :right t) (:title "Lines") (:title "At") (:title "Changelog"))
     (mapcar
      (lambda (event)
        (if (plist-get event :hash)
            (pcase-let ((`(,when ,hash ,subject ,refs ,versions)
                         (vigil-status--commit-cells event)))
              (list when (propertize "◆" 'face 'vigil-ui-good)
                    (concat hash " " (propertize subject 'face 'vigil-ui-strong))
                    "" "" refs versions))
          (pcase-let ((`(,files ,lines) (vigil-status--turn-after event)))
            (list (vigil-status--clock (plist-get event :start))
                  (propertize (number-to-string (plist-get event :index))
                              'face 'vigil-ui-strong)
                  (or (vigil-survey-step-text (plist-get event :prompt)) "")
                  files lines "" ""))))
      events)
     (mapcar (lambda (event)
               (if (plist-get event :hash)
                   (list 'vigil-status-commit (plist-get event :hash))
                 (vigil-status--turn-properties event)))
             events))
    (when (and vigil-status--root
               (file-exists-p (expand-file-name vigil-status-changelog vigil-status--root)))
      (insert "\n"
              (propertize
               (format "◆ is a commit; Changelog names the versions it added to %s.\n"
                       vigil-status-changelog)
               'face 'vigil-ui-dim)))))

(defun vigil-status--asks (index)
  "The requests made in the turn INDEX of this session, the oldest first."
  (cdr (assq index (plist-get vigil-status--context :asks))))

(defun vigil-status--cost-said (requests &optional parts)
  "What REQUESTS come to at list prices, said; nil where no price is known.
With PARTS, of what: read from the cache, written to it, read afresh, and
what the agent wrote."
  (when-let* ((cost (vigil-tokens-cost requests)))
    (pcase-let ((`(,total ,read ,fresh ,kept ,wrote) cost))
      (if (not parts)
          (vigil-tokens-dollars total)
        (format "%s   cache read %s · cache write %s · uncached %s · output %s"
                (vigil-tokens-dollars total) (vigil-tokens-dollars read)
                (vigil-tokens-dollars kept) (vigil-tokens-dollars fresh)
                (vigil-tokens-dollars wrote))))))

(defun vigil-status--rebuild-why (why idle)
  "Why the cache was rebuilt, in a few words: WHY, and how long it was IDLE."
  (pcase why
    ('idle (format "idle %s" (vigil-status--duration (or idle 0))))
    ('summarized "summarized")
    (_ "prefix changed")))

(defun vigil-status--cache-said (ledger)
  "How LEDGER's requests used the cache, in a line; nil where nothing is known."
  (when-let* ((requests (vigil-tokens-requests ledger))
              (share (vigil-tokens-cached-share requests)))
    (let ((rebuilds (vigil-tokens-rebuilds ledger)))
      (format "%d%% read from cache%s"
              (floor (* 100 share))
              (if rebuilds
                  (format " · rebuilt %s, %s"
                          (if (cdr rebuilds) (format "%d times" (length rebuilds)) "once")
                          (or (vigil-status--cost-said (mapcar #'car rebuilds))
                              (vigil-tokens-said
                               (cl-loop for (request) in rebuilds
                                        sum (vigil-tokens-request-context request)))))
                "")))))

(defun vigil-status--insert-rebuilds (ledger width)
  "Insert where LEDGER's cache was rebuilt: when, how much, at what cost, and why.
Nothing, where it never was."
  (when-let* ((rebuilds (vigil-tokens-rebuilds ledger)))
    (vigil-ui-heading "Cache rebuilt")
    (let ((turn-of (lambda (request)
                     (car (cl-find-if (lambda (entry) (memq request (cdr entry)))
                                      (plist-get vigil-status--context :asks))))))
      (vigil-ui-insert-table
       '((:title "#" :right t) (:title "When") (:title "Written" :right t)
         (:title "Cost" :right t) (:title "Why" :flex t))
       (mapcar (pcase-lambda (`(,request ,why ,idle))
                 (list (if-let* ((index (funcall turn-of request)))
                           (number-to-string index)
                         "")
                       (if (plist-get request :time)
                           (vigil-status--clock (plist-get request :time))
                         "")
                       (vigil-tokens-said (+ (or (plist-get request :kept) 0)
                                             (or (plist-get request :kept-hour) 0)))
                       (or (vigil-status--cost-said (list request)) "")
                       (vigil-status--rebuild-why why idle)))
               rebuilds)
       (mapcar (pcase-lambda (`(,request . ,_))
                 (when-let* ((index (funcall turn-of request)))
                   (list 'vigil-status-turn index)))
               rebuilds)
       width))))

(defun vigil-status--insert-context ()
  "Insert the context view: what the agent's context is made of, and how it grew.
Of what sectors it is now, each with what is of it beside the list or under
its line; what each prompt added, the last first, with where it was
summarized; and the biggest things in it."
  (let* ((ledger (plist-get vigil-status--context :ledger))
         (width (vigil-ui-width)))
    (if (null ledger)
        (insert "Nothing is known of this session's context: its reports name no file of its
conversation that can be read.  Claude Code's is read; pi's is not.\n")
      (let* ((items (vigil-tokens-items ledger))
             (sums (vigil-tokens-by-sector items))
             (added (plist-get vigil-status--context :turns))
             (summaries (reverse (vigil-tokens-ledger-summaries ledger)))
             (turns (reverse vigil-status--turns)) ; the last first
             (most (apply #'max 0.0 (mapcar (lambda (entry) (vigil-tokens-sum (cddr entry)))
                                            added)))
             (of (vigil-status--context-turns)))
        (vigil-ui-sheet
         `(("Context" . ,(format "%s tokens now" (vigil-tokens-said (vigil-tokens-sum items))))
           ("Summarized" . ,(and summaries
                                 (string-join
                                  (mapcar (lambda (summary)
                                            (string-remove-prefix
                                             "summarized "
                                             (vigil-status--summary-said summary)))
                                          summaries)
                                  "; ")))
           ("Carried" . ,(let ((requests (vigil-tokens-ledger-requests ledger)))
                           (and (> requests 0)
                                (format "%s over %s"
                                        (vigil-tokens-said
                                         (vigil-tokens-carried-sum
                                          ledger (vigil-tokens-items ledger t)))
                                        (vigil-ui-plural requests "request")))))
           ("Cost" . ,(vigil-status--cost-said (vigil-tokens-requests ledger) t))
           ("Cache" . ,(vigil-status--cache-said ledger))))
        (insert "\n  " (vigil-status--sectors-bar sums (max 10 (- width 4))) "\n\n")
        (vigil-status--insert-sectors
         sums width
         (lambda (sector) (vigil-status--insert-sector sector items width of 4)))
        (vigil-ui-heading "By prompt" "what each added, the last first")
        (pcase-let ((`(,header . ,lines)
                     (vigil-ui-table
                      '((:title "#" :right t) (:title "When") (:title "Context" :right t)
                        (:title "Added" :right t) (:title "Cost" :right t)
                        (:title "Of what") (:title "Prompt" :flex t))
                      (mapcar
                       (lambda (turn)
                         (let ((entry (assq (plist-get turn :index) added)))
                           (list (propertize (number-to-string (plist-get turn :index))
                                             'face 'vigil-ui-strong)
                                 (vigil-status--clock (plist-get turn :start))
                                 (if (cadr entry) (vigil-tokens-said (cadr entry)) "")
                                 (if entry
                                     (concat "+" (vigil-tokens-said
                                                  (vigil-tokens-sum (cddr entry))))
                                   "")
                                 (if-let* ((cost (vigil-tokens-cost
                                                  (vigil-status--asks (plist-get turn :index)))))
                                     (vigil-tokens-dollars (car cost))
                                   "")
                                 (vigil-status--sectors-bar-in-list (cddr entry) most)
                                 (or (vigil-survey-step-text (plist-get turn :prompt)) ""))))
                       turns)
                      width)))
          (insert header "\n")
          (dolist (turn turns)
            ;; Summarized under this prompt or after it: before the next.
            (while (and summaries
                        (>= (or (plist-get (car (last summaries)) :time) 0)
                            (plist-get turn :start)))
              (insert (propertize
                       (format "      %s\n"
                               (vigil-status--summary-said (car (last summaries))))
                       'face 'vigil-ui-busy))
              (setq summaries (butlast summaries)))
            (insert (apply #'propertize (concat (pop lines) "\n")
                           (vigil-status--turn-properties turn)))))
        (vigil-status--insert-rebuilds ledger width)
        (let ((biggest (vigil-status--biggest items vigil-status-context-biggest)))
          (vigil-ui-heading "The biggest in it now"
                            (format "%d of %d" (length biggest) (length items)))
          (vigil-status--insert-items biggest width of))))))

;;;; A subagent, and the list of them

(defun vigil-status--subagent-state (subagent)
  "How SUBAGENT stands, where it did not simply end well: a word, or none."
  (pcase (plist-get subagent :status)
    ('running (propertize "running" 'face 'vigil-ui-busy))
    ('failed (propertize "failed" 'face 'vigil-ui-bad))
    ('interrupted (propertize "left off" 'face 'vigil-ui-bad))
    (_ "")))

(defun vigil-status--subagent-files (subagent)
  "The files SUBAGENT wrote, by their names in the repository, in order.
Those it edited, and those that differed after a command of its."
  (let (files)
    (dolist (call (plist-get subagent :calls))
      (dolist (file (if (eq (vigil-survey-step-kind call) 'edit)
                        (when-let* ((file (vigil-survey-step-file call)))
                          (list (if vigil-status--root
                                    (file-relative-name file vigil-status--root)
                                  file)))
                      (and (vigil-status--wrote-p call)
                           (vigil-status--call-changed call))))
        (cl-pushnew file files :test #'equal)))
    (nreverse files)))

(defun vigil-status--subagent-turn (subagent)
  "SUBAGENT as a turn is: its beginning and end, and its calls."
  (list :start (plist-get subagent :start)
        :end (+ (plist-get subagent :start) (vigil-status--subagent-took subagent))
        :calls (plist-get subagent :calls)))

(defun vigil-status--insert-subagent (subagent indent)
  "Insert SUBAGENT in full: what it was asked, did, changed and reported.
The name of each part INDENT spaces in, and the part two more."
  (let* ((id (plist-get subagent :id))
         (launch (plist-get subagent :launch))
         (calls (plist-get subagent :calls))
         (files (vigil-status--subagent-files subagent))
         (report (plist-get subagent :report))
         (asked (or (and launch (vigil-survey-step-prompt launch))
                    (plist-get subagent :asked)))
         (start (plist-get subagent :start))
         (label (lambda (text)
                  (insert (propertize (concat (make-string indent ?\s) text "\n")
                                      'face 'vigil-ui-dim)))))
    (funcall label "Asked")
    (vigil-ui-block (or asked "Not known: the call that launched it was not reported.")
                    (+ indent 2) 'vigil-ui-prompt
                    'vigil-status-subagent id 'vigil-status-text asked)
    (when calls
      (funcall label (vigil-status--counts calls))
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
                    (vigil-ui-width) (+ indent 2))))
        (dolist (call calls)
          (insert (propertize (concat (pop rows) "\n")
                              'vigil-status-call (vigil-survey-step-id call))))))
    (when files
      (funcall label (format "Wrote %s" (vigil-ui-plural (length files) "file")))
      (dolist (file files)
        (insert (propertize (concat (make-string (+ indent 2) ?\s) file "\n")
                            'vigil-status-file file))))
    (funcall label (cond (report "Reported")
                         ((eq (plist-get subagent :status) 'running) "No report yet")
                         (t "No report of it was kept")))
    (when report
      (vigil-ui-block (vigil-ui-markdown report) (+ indent 2) 'vigil-ui-dim
                      'vigil-status-subagent id 'vigil-status-text report))))

(defun vigil-status--by-said (call)
  "Who made CALL, where it was not the agent itself: its subagent's kind."
  (if-let* ((id (vigil-survey-step-agent call))
            ((not (vigil-status--own-p call))))
      (propertize (concat "↳ " (or (plist-get (vigil-status--subagent id) :type)
                                   "subagent"))
                  'face 'vigil-ui-kind-subagent)
    ""))

(defun vigil-status--insert-subagents ()
  "Insert the subagents view: each one, what it was asked and how it went.
What each did is beside the list, with the detail; else under its line."
  (let* ((subagents (reverse (vigil-status--listed-subagents))) ; the last first
         (width (vigil-ui-width))
         (running (cl-count 'running subagents
                            :key (lambda (subagent) (plist-get subagent :status))))
         (table (vigil-ui-table
                 '((:title "#" :right t) (:title "When") (:title "Took" :right t)
                   (:title "Kind") (:title "") (:title "Calls" :right t)
                   (:title "Files" :right t) (:title "Asked" :flex t))
                 (mapcar
                  (lambda (subagent)
                    (let ((files (vigil-status--subagent-files subagent)))
                      (list (if (plist-get subagent :turn)
                                (number-to-string (plist-get subagent :turn))
                              "")
                            (vigil-status--clock (plist-get subagent :start))
                            (concat (vigil-status--duration
                                     (vigil-status--subagent-took subagent))
                                    (if (eq (plist-get subagent :status) 'running) "…" ""))
                            (propertize (or (plist-get subagent :type) "?")
                                        'face 'vigil-ui-kind-subagent)
                            (vigil-status--subagent-state subagent)
                            (number-to-string (length (plist-get subagent :calls)))
                            (if files (number-to-string (length files)) "")
                            (or (plist-get subagent :asked) ""))))
                  subagents)
                 width))
         (lines (cdr table)))
    (if (null subagents)
        (insert (if vigil-status--of
                    "This subagent has launched none of its own.\n"
                  "This session has launched no subagent.\n"))
      (vigil-ui-sheet
       `(("Subagents" . ,(format "%d, %d running, the last first"
                                 (length subagents) running))
         ("In all" . ,(format "%s of work, %s"
                              (vigil-status--duration
                               (apply #'+ (mapcar #'vigil-status--subagent-took subagents)))
                              (vigil-ui-plural
                               (apply #'+ (mapcar (lambda (subagent)
                                                    (length (plist-get subagent :calls)))
                                                  subagents))
                               "call")))))
      (insert "\n" (car table) "\n"))
    (dolist (subagent subagents)
      (insert (propertize (concat (pop lines) "\n")
                          'vigil-status-subagent (plist-get subagent :id)
                          'vigil-status-heading t
                          'vigil-status-text (plist-get subagent :report)))
      (unless vigil-status--detail
        (let ((body (point)))
          (vigil-status--insert-subagent subagent 4)
          (insert "\n")
          ;; One at work shows what it is doing; the rest wait to be opened.
          (vigil-status--make-fold body (list 'subagents (plist-get subagent :id))
                                   (not (eq (plist-get subagent :status) 'running))))))
    (when subagents
      (insert "\n" (propertize "# is the prompt it was launched under.  " 'face 'vigil-ui-dim)
              (propertize "i" 'face 'vigil-ui-key)
              (propertize " goes into the one at point: every view, of it alone.  "
                          'face 'vigil-ui-dim)
              (propertize "U" 'face 'vigil-ui-key)
              (propertize " shows them at work together.\n" 'face 'vigil-ui-dim)))))

;;;; What the commands used, and how often

(defvar vigil-status--uses-known (make-hash-table :test #'equal)
  "What each command uses, by its text: see `vigil-purpose-uses'.")

(defun vigil-status--rows-took (rows)
  "How long ROWS, each (TURN . CALL), took in all, in seconds."
  (cl-loop for (_ . call) in rows sum (or (vigil-status--took call) 0)))

(defun vigil-status--uses (call &optional leading)
  "What the command CALL used, as `vigil-purpose-uses' names it.
With LEADING, only what led: not what was only given another's output."
  (when-let* ((command (vigil-survey-step-command call))
              ((stringp command)))
    (vigil-command-remember vigil-status--uses-known (cons command leading)
                            (lambda () (vigil-purpose-uses command leading)))))

(defun vigil-status--led (name rows)
  "Those of ROWS, commands that used the program NAME, that it led."
  (seq-filter (lambda (row) (member name (vigil-status--uses (cdr row) t))) rows))

(defun vigil-status--programs ()
  "What this session's commands used: ((NAME . ROWS) ...).
NAME is a program, or a script one was given, as `vigil-purpose-uses' names
it; ROWS are the commands that used it, each (TURN . CALL), as they ran.  The
most used first, or with `vigil-status--by-duration' the one that led the
commands that took longest; among equals, the one used first."
  (let ((of (make-hash-table :test #'equal))
        (names nil))
    (dolist (turn vigil-status--turns)
      (dolist (call (plist-get turn :calls))
        (when (eq (vigil-survey-step-kind call) 'command)
          (dolist (name (vigil-status--uses call))
            (unless (gethash name of) (push name names))
            (push (cons turn call) (gethash name of))))))
    (let ((entries (mapcar (lambda (name) (cons name (reverse (gethash name of))))
                           (nreverse names)))
          (measure (if vigil-status--by-duration
                       (lambda (entry)
                         (vigil-status--rows-took
                          (vigil-status--led (car entry) (cdr entry))))
                     (lambda (entry) (length (cdr entry))))))
      ;; `sort' keeps equals in the order they were in.
      (sort entries (lambda (a b) (> (funcall measure a) (funcall measure b)))))))

(defun vigil-status--program-where (name)
  "Where the program or script NAME is now, as a list says it; \"\" if nowhere.
On the path, or a file of this session's repository."
  (if-let* ((file (or (and (not (string-search "/" name)) (executable-find name))
                      (when-let* ((root vigil-status--root)
                                  (file (expand-file-name name root))
                                  ((file-regular-p file)))
                        file))))
      (vigil-status--file-said file)
    ""))

(defun vigil-status--insert-program-commands (rows width &optional indent)
  "Insert ROWS, the commands that used one program, the longest first."
  (let ((rows (sort (copy-sequence rows)
                    (lambda (a b) (> (or (vigil-status--took (cdr a)) 0)
                                     (or (vigil-status--took (cdr b)) 0))))))
    (vigil-ui-insert-table
     '((:title "#" :right t) (:title "When") (:title "Took" :right t) (:title "")
       (:title "Command" :flex t))
     (mapcar (pcase-lambda (`(,turn . ,call))
               (list (number-to-string (plist-get turn :index))
                     (vigil-status--clock (vigil-survey-step-time call))
                     (vigil-status--duration (vigil-status--took call))
                     (vigil-status--state-said call)
                     (vigil-status--call-said call)))
             rows)
     (mapcar (pcase-lambda (`(,turn . ,call))
               (list 'vigil-status-call (vigil-survey-step-id call)
                     'vigil-status-turn (plist-get turn :index)))
             rows)
     width indent)))

(defun vigil-status--measures (rows)
  "ROWS, calls each (TURN . CALL), in four cells: how many, how long in all,
how long each on average, and the longest."
  (let ((took (delq nil (mapcar (lambda (row) (vigil-status--took (cdr row))) rows))))
    (list (number-to-string (length rows))
          (if took (vigil-status--duration (apply #'+ took)) "")
          (if took (vigil-status--duration (/ (apply #'+ took) (length took))) "")
          (if took (vigil-status--duration (apply #'max took)) ""))))

(defun vigil-status--insert-programs ()
  "Insert the programs view: what the session's commands used, how often.
Each program, and each script one was given: in how many commands, how long
the ones it led took and how much of all the time that is, how long all of
them took, on average and at most, how many failed, and where it is.  Under
its line or beside the list, the commands that used it.  Then the
agent's own tools, counted the same way."
  (let* ((entries (vigil-status--programs))
         (width (vigil-ui-width))
         (commands nil) (calls nil))
    (dolist (turn vigil-status--turns)
      (dolist (call (plist-get turn :calls))
        (push (cons turn call) calls)
        (when (eq (vigil-survey-step-kind call) 'command)
          (push (cons turn call) commands))))
    (let ((total (vigil-status--rows-took commands)))
      (vigil-ui-sheet
       `(("Programs" . ,(format "%d, in %s that took %s in all" (length entries)
                                (vigil-ui-plural (length commands) "command")
                                (vigil-status--duration total)))
         ("Order" . ,(concat (if vigil-status--by-duration
                                 "longest led first"
                               "most used first")
                             "   " (propertize "D" 'face 'vigil-ui-key)
                             (propertize " changes it" 'face 'vigil-ui-dim)))))
      (insert "\n")
      (pcase-let ((`(,header . ,lines)
                   (vigil-ui-table
                    '((:title "Uses" :right t) (:title "Led" :right t)
                      (:title "Share" :right t) (:title "Took" :right t)
                      (:title "Mean" :right t)
                      (:title "Longest" :right t) (:title "Failed" :right t)
                      (:title "Program") (:title "Where" :flex t))
                    (mapcar
                     (pcase-lambda (`(,name . ,rows))
                       (pcase-let ((`(,uses ,took ,mean ,longest) (vigil-status--measures rows))
                                   (failed (cl-count 'failed rows
                                                     :key (lambda (row)
                                                            (vigil-survey-step-status
                                                             (cdr row))))))
                         (list uses
                               (let ((led (vigil-status--led name rows)))
                                 (if led (vigil-status--duration (vigil-status--rows-took led)) ""))
                               ;; Of all the commands' time, how much it led.
                               (let ((led (vigil-status--rows-took
                                           (vigil-status--led name rows))))
                                 (if (and (> total 0) (> led 0))
                                     (let ((share (* 100 (/ led (float total)))))
                                       (if (< share 0.5) "<1%" (format "%d%%" (round share))))
                                   ""))
                               took mean longest
                               (if (> failed 0)
                                   (propertize (number-to-string failed) 'face 'vigil-ui-bad)
                                 "")
                               (propertize name 'face 'vigil-ui-strong)
                               (propertize (vigil-status--program-where name)
                                           'face 'vigil-ui-dim))))
                     entries)
                    width)))
        (insert header "\n")
        (pcase-dolist (`(,name . ,rows) entries)
          (insert (propertize (concat (pop lines) "\n")
                              'vigil-status-program name 'vigil-status-heading t))
          (unless vigil-status--detail
            (let ((body (point)))
              (vigil-status--insert-program-commands rows width 4)
              (vigil-status--make-fold body (list 'program name) t))))))
    ;; The agent's own tools: a command is a call of one of them.
    (let (tools)
      (dolist (row (nreverse calls))
        (let ((name (or (vigil-survey-step-name (cdr row)) "?")))
          (push row (alist-get name tools nil nil #'equal))))
      (setq tools (sort tools (lambda (a b) (> (length (cdr a)) (length (cdr b))))))
      (vigil-ui-heading "Agent tools")
      (vigil-ui-insert-table
       '((:title "Calls" :right t) (:title "Took" :right t) (:title "Mean" :right t)
         (:title "Longest" :right t) (:title "Tool" :flex t))
       (mapcar (pcase-lambda (`(,name . ,rows))
                 (append (vigil-status--measures rows) (list name)))
               tools)
       nil width))))

;;;; What was done again

(defun vigil-status--prompts-said (rows)
  "The prompts ROWS, each (TURN . CALL), were under: their numbers, a few."
  (let ((under (sort (delete-dups (mapcar (lambda (row) (plist-get (car row) :index)) rows))
                     #'<)))
    (concat (mapconcat #'number-to-string (seq-take under 6) " ")
            (if (> (length under) 6) " …" ""))))

(defun vigil-status--rework-commands ()
  "The commands this session ran more than once: ((COMMAND . ROWS) ...).
ROWS are its runs, each (TURN . CALL), as they ran.  Those that took longest
in all first."
  (let ((of (make-hash-table :test #'equal)) (order nil))
    (dolist (turn vigil-status--turns)
      (dolist (call (plist-get turn :calls))
        (when-let* (((eq (vigil-survey-step-kind call) 'command))
                    (command (vigil-survey-step-command call))
                    ((stringp command))
                    (command (string-trim command)))
          (unless (gethash command of) (push command order))
          (push (cons turn call) (gethash command of)))))
    (sort (cl-loop for command in (nreverse order)
                   for rows = (reverse (gethash command of))
                   when (cdr rows) collect (cons command rows))
          (lambda (a b) (> (vigil-status--rows-took (cdr a))
                           (vigil-status--rows-took (cdr b)))))))

(defun vigil-status--rework-reads ()
  "The files this session read more than once: ((FILE TOKENS AGAIN . ITEMS) ...).
TOKENS is what the reads came to in all, AGAIN what all but the first did,
and ITEMS the reads, as its context has them.  The one read again for most
first."
  (when-let* ((ledger (plist-get vigil-status--context :ledger)))
    (sort (cl-loop for (file tokens . items)
                   in (vigil-status--by-file
                       (seq-filter (lambda (item) (eq (vigil-tokens-item-sector item) 'read))
                                   (vigil-tokens-items ledger t)))
                   when (and (cdr items)
                             ;; A file: not a directory a command went to, nor
                             ;; a pattern that names many.
                             (not (string-match-p "[*?]" file))
                             (not (file-directory-p
                                   (expand-file-name file (or vigil-status--root "/")))))
                   collect (let ((first (/ (vigil-tokens-size (car items))
                                           (max 1 (length (vigil-tokens-item-files
                                                           (car items)))))))
                             (cons file (cons tokens (cons (max 0.0 (- tokens first)) items)))))
          (lambda (a b) (> (nth 2 a) (nth 2 b))))))

(defun vigil-status--rework-edits ()
  "The files this session wrote more than once: ((FILE WRITTEN STANDS . ROWS) ...).
WRITTEN is how many lines its edits wrote in all; STANDS how many lines the
file has more than when the session began, as the snapshots say, or nil
where they say nothing; ROWS the edits, each (TURN . CALL).  The one with
most written that does not stand first."
  (let ((of (make-hash-table :test #'equal)) (order nil)
        (changes (plist-get vigil-status--built :changes)))
    (dolist (turn vigil-status--turns)
      (dolist (call (plist-get turn :calls))
        (when-let* (((eq (vigil-survey-step-kind call) 'edit))
                    (file (vigil-survey-step-file call))
                    (file (vigil-status--file-said file)))
          (unless (gethash file of) (push file order))
          (push (cons turn call) (gethash file of)))))
    (sort (cl-loop for file in (nreverse order)
                   for rows = (reverse (gethash file of))
                   when (cdr rows)
                   collect (let ((change (cl-find file changes
                                                  :key (lambda (change) (plist-get change :file))
                                                  :test #'equal)))
                             (cons file
                                   (cons (cl-loop for (_ . call) in rows
                                                  sum (or (vigil-survey-step-lines call) 0))
                                         (cons (and changes
                                                    (or (plist-get change :added) 0))
                                               rows)))))
          (lambda (a b) (> (- (nth 1 a) (or (nth 2 a) 0))
                           (- (nth 1 b) (or (nth 2 b) 0)))))))

(defun vigil-status--insert-rework ()
  "Insert the rework view: what the session did more than once.
The commands it ran again, with how many of the runs failed; the files it
read again, and what the reads after the first came to; and the files it
wrote again, with how much of what it wrote stands."
  (let* ((commands (vigil-status--rework-commands))
         (reads (vigil-status--rework-reads))
         (edits (vigil-status--rework-edits))
         (width (vigil-ui-width))
         (failed (lambda (rows)
                   (cl-count 'failed rows
                             :key (lambda (row) (vigil-survey-step-status (cdr row))))))
         (written (cl-loop for (_ lines . _) in edits sum lines))
         (stands (and edits (cl-every (lambda (entry) (nth 2 entry)) edits)
                      (cl-loop for (_ lines kept . _) in edits sum (min lines kept)))))
    (vigil-ui-sheet
     `(("Rerun" . ,(and commands
                        (format "%s · %d runs · %d failed · %s"
                                (vigil-ui-plural (length commands) "command")
                                (cl-loop for (_ . rows) in commands sum (length rows))
                                (cl-loop for (_ . rows) in commands
                                         sum (funcall failed rows))
                                (vigil-status--duration
                                 (cl-loop for (_ . rows) in commands
                                          sum (vigil-status--rows-took rows))))))
       ("Reread" . ,(and reads
                         (format "%s · %s tokens again"
                                 (vigil-ui-plural (length reads) "file")
                                 (vigil-tokens-said
                                  (cl-loop for (_ _ again . _) in reads sum again)))))
       ("Rewritten" . ,(and edits
                            (concat
                             (format "%s · %d lines written"
                                     (vigil-ui-plural (length edits) "file") written)
                             (if (and stands (> written 0))
                                 (format " · %d stand (%d%%)" stands
                                         (round (* 100 (/ (float stands) written))))
                               ""))))))
    (unless (or commands reads edits)
      (insert "Nothing was done twice.\n"))
    (when commands
      (vigil-ui-heading "Commands run again")
      (vigil-ui-insert-table
       '((:title "Runs" :right t) (:title "Failed" :right t) (:title "Took" :right t)
         (:title "Prompts") (:title "Command" :flex t))
       (mapcar (pcase-lambda (`(,_ . ,rows))
                 (let ((bad (funcall failed rows)))
                   (list (number-to-string (length rows))
                         (if (> bad 0)
                             (propertize (number-to-string bad) 'face 'vigil-ui-bad)
                           "")
                         (vigil-status--duration (vigil-status--rows-took rows))
                         (vigil-status--prompts-said rows)
                         (vigil-status--call-said (cdr (car (last rows)))))))
               commands)
       ;; A line is its command's last run.
       (mapcar (pcase-lambda (`(,_ . ,rows))
                 (let ((last (car (last rows))))
                   (list 'vigil-status-call (vigil-survey-step-id (cdr last))
                         'vigil-status-turn (plist-get (car last) :index))))
               commands)
       width))
    (when reads
      (let ((turns (vigil-status--context-turns)))
        (vigil-ui-heading "Files read again")
        (vigil-ui-insert-table
         '((:title "Reads" :right t) (:title "Tokens" :right t) (:title "Again" :right t)
           (:title "Prompts") (:title "File" :flex t))
         (mapcar (pcase-lambda (`(,file ,tokens ,again . ,items))
                   (list (number-to-string (length items))
                         (vigil-tokens-said tokens)
                         (vigil-tokens-said again)
                         (let ((under (sort (delete-dups
                                             (delq nil (mapcar (lambda (item)
                                                                 (gethash item turns))
                                                               items)))
                                            #'<)))
                           (concat (mapconcat #'number-to-string (seq-take under 6) " ")
                                   (if (> (length under) 6) " …" "")))
                         file))
                 reads)
         (mapcar (pcase-lambda (`(,file . ,_)) (list 'vigil-status-path file)) reads)
         width)))
    (when edits
      (vigil-ui-heading "Files written again")
      (vigil-ui-insert-table
       '((:title "Edits" :right t) (:title "Written" :right t) (:title "Stands" :right t)
         (:title "Prompts") (:title "File" :flex t))
       (mapcar (pcase-lambda (`(,file ,lines ,kept . ,rows))
                 (list (number-to-string (length rows))
                       (number-to-string lines)
                       (if kept (number-to-string kept) "")
                       (vigil-status--prompts-said rows)
                       file))
               edits)
       (mapcar (pcase-lambda (`(,file . ,_)) (list 'vigil-status-path file)) edits)
       width))))

;;;; Which there are, and the lines above them

(defconst vigil-status-views
  '((status "s" "Status" vigil-status--insert-status)
    (prompts "P" "Prompts" vigil-status--insert-prompts)
    (answers "a" "Answers" vigil-status--insert-answers)
    (commands "c" "Commands" vigil-status--insert-commands)
    (programs "m" "Programs" vigil-status--insert-programs)
    (rework "e" "Rework" vigil-status--insert-rework)
    (subagents "u" "Subagents" vigil-status--insert-subagents)
    (changes "l" "Changes" vigil-status--insert-changes)
    (build "b" "Build" vigil-status--insert-build)
    (context "x" "Context" vigil-status--insert-context))
  "The views of a session: each (VIEW KEY NAME DRAW).
KEY shows it, NAME is what its tab says, and DRAW inserts it.")

(defun vigil-status--set-lines ()
  "Say what this buffer is of in its header line, and its views in its tab line."
  (setq header-line-format
        (vigil-ui-header
         (propertize vigil-status--session 'face 'vigil-ui-strong)
         (when-let* ((of (vigil-status--subagent vigil-status--of)))
           (concat (propertize (concat "↳ " (or (plist-get of :type) "subagent"))
                               'face 'vigil-ui-kind-subagent)
                   (if (plist-get of :asked)
                       (concat "  " (vigil-ui-cut (plist-get of :asked) 40))
                     "")))
         (propertize (if vigil-status--root
                         (abbreviate-file-name (directory-file-name vigil-status--root))
                       "in no repository")
                     'face 'vigil-ui-dim)
         (and vigil-status--branch (propertize vigil-status--branch 'face 'vigil-ui-dim))
         (and (fboundp 'vigil-fork-origin-said)
              (when-let* ((said (vigil-fork-origin-said vigil-status--session)))
                (propertize said 'face 'vigil-ui-kind-subagent)))
         (and (not (vigil-status--agent vigil-status--session))
              (propertize "not open in this Emacs" 'face 'vigil-ui-dim)))
        tab-line-format
        (vigil-ui-tabs vigil-status-views vigil-status--view
                       (concat (propertize "?" 'face 'vigil-ui-key) " menu"))))

(provide 'vigil-status-views)
;;; vigil-status-views.el ends here
