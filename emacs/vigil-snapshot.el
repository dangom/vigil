;;; vigil-snapshot.el --- What changed after a prompt -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, vc

;;; Commentary:

;; `vigil snapshot' (bin/vigil), as a hook, keeps what a repository's files
;; were when each prompt was given and when the agent stopped: commits in
;; the repository's own .git that nothing else points to, held by one ref's
;; reflog.  Two of them are a diff.  This shows the one that is what changed
;; after a prompt:
;;
;; - from the snapshot kept when the prompt was given;
;; - to the last one kept when its agent stopped, before its next prompt;
;;   or, where it never said it stopped, to that next prompt's; or, where
;;   there is none yet, to one taken now.
;;
;; One is also kept before and after each command the agent ran, where the
;; files had changed: those are read here, and what a command changed is
;; vigil-effects.el's to show.
;;
;; A snapshot is of the repository, not of an agent: what changed between
;; two is everything that changed, whoever changed it.  So each file is
;; said beside, from the archive (vigil-history.el), to be one this prompt's
;; edits or commands changed, one another prompt's did, or one nothing is
;; known to have changed; and other agents at work in the repository
;; meanwhile are named.
;;
;; The diff is Magit's where Magit is there, between two commits like any
;; other; and git's own, in a buffer, where it is not.  A prompt given
;; before snapshots were kept has none: what the archive has of its edits is
;; shown in its place, and said to be less.
;;
;; A prompt's diff is one of several, and the buffer steps among them
;; (`vigil-snapshot-step-mode'): to the next prompt of its session and the
;; one before; narrowed to the code, the tests or the documentation, or to
;; what the prompt is known to have written; its files by name, by kind or
;; the most changed first; back to the prompt in its session's buffer; and
;; to the prompts as a list.  That list is `vigil-snapshot-log': the
;; prompts given in a repository, the newest first, each with how many
;; files and lines changed after it, as a log of commits is.
;;
;; Needs vigil-history.el, vigil-codebase.el, vigil-purpose.el, git and
;; bin/vigil; not cooked.  What Magit is given is vigil-magit.el's to give,
;; and a session's buffer is vigil-status.el's: neither is loaded until it
;; is asked for.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vigil-history)
(require 'vigil-git)
(require 'vigil-base)
(require 'vigil-codebase)
(require 'vigil-purpose)

(declare-function vigil-magit-show-range "vigil-magit")

(defgroup vigil-snapshot nil
  "What changed after a prompt."
  :group 'vigil)

(defcustom vigil-snapshot-ref "refs/worktree/vigil/snapshots"
  "The ref snapshots are kept under: bin/vigil's VIGIL_SNAPSHOT_REF."
  :type 'string)

(defcustom vigil-snapshot-program nil
  "The vigil program, to take a snapshot now with.
Nil for the one beside this file (../bin/vigil), or else on the path."
  :type '(choice (const :tag "Find it" nil) file))

(defcustom vigil-snapshot-use-magit t
  "Whether a diff is shown by Magit where Magit is there."
  :type 'boolean)

(defconst vigil-snapshot--directory
  (file-name-directory (or load-file-name buffer-file-name default-directory))
  "Where this file is.")

;;;; The snapshots of a repository

(defun vigil-snapshot--word (word)
  "WORD of a snapshot's message, or nil where it says it is not known."
  (and word (not (equal word "-")) word))

(defun vigil-snapshot-list (root &optional newest)
  "The snapshots kept of the repository at ROOT, oldest first: plists.
:commit and :tree; :time, when it was taken; :event, the hook's event it
was taken for (\"UserPromptSubmit\", \"Stop\", or \"View\" for one taken to
look); :session and :prompt, the ids of the agent's session and of the
prompt; :host, the hosted session's name; :agent, the program that was
given the prompt, \"claude\" or \"pi\".  Nil for what is not known.

One taken before or after a command the agent ran (\"PreToolUse\",
\"PostToolUse\", \"PostToolUseFailure\") has two more: :call, the call's id,
and :before, the commit of the snapshot kept last before it.  Such a one is
kept only where the files differed from that one: after a call, the two are
what the call changed.

With NEWEST, a number, only that many of the newest."
  (let ((text (apply #'vigil-git root "log" "-g" "--format=%H%x1f%T%x1f%ct%x1f%s"
                     (append (and newest (list "-n" (number-to-string newest)))
                             (list vigil-snapshot-ref "--"))))
        found)
    (dolist (line (split-string (or text "") "\n" t))
      (pcase (split-string line "\x1f")
        (`(,commit ,tree ,time ,subject)
         (pcase (split-string subject " " t)
           (`("vigil" ,event ,session ,prompt ,host . ,more)
            (push (list :commit commit :tree tree
                        :time (string-to-number time)
                        :event (vigil-snapshot--word event)
                        :session (vigil-snapshot--word session)
                        :prompt (vigil-snapshot--word prompt)
                        :host (vigil-snapshot--word host)
                        :agent (vigil-snapshot--word (car more))
                        :call (vigil-snapshot--word (nth 1 more))
                        :before (vigil-snapshot--word (nth 2 more)))
                  found))))))
    ;; The reflog is newest first.
    found))

(defun vigil-snapshot--program ()
  "The vigil program, or nil if there is none to be found."
  (or vigil-snapshot-program
      (let ((beside (expand-file-name "../bin/vigil" vigil-snapshot--directory)))
        (and (file-executable-p beside) beside))
      (executable-find "vigil")))

(defun vigil-snapshot-take (root)
  "Keep a snapshot of the repository at ROOT now, and give it as a plist.
Nil where it could not be taken."
  (when-let* ((program (vigil-snapshot--program))
              (commit (with-temp-buffer
                        (let ((default-directory (file-name-as-directory root)))
                          (and (eq 0 (ignore-errors
                                       (call-process program nil '(t nil) nil
                                                     "snapshot" "--now"
                                                     (expand-file-name root))))
                               (string-trim (buffer-string))))))
              ((not (string-empty-p commit))))
    (cl-find commit (vigil-snapshot-list root)
             :key (lambda (snapshot) (plist-get snapshot :commit)) :test #'equal)))

(defun vigil-snapshot-window (root prompt &optional snapshots kept)
  "From which snapshot to which is what changed after PROMPT, a prompt's id.
In the repository at ROOT, of whose SNAPSHOTS, by default all that are kept.
A plist, or nil where none was kept when PROMPT was given:
:from, the snapshot kept then;
:to, the one that ends it, and :end, which that is: `stopped', the last
  kept when its agent stopped before being given its next prompt;
  `next-prompt', the one kept at that next prompt, the agent not having said
  it stopped; `now', one taken now, there being neither.  :to is nil where
  one had to be taken now and could not be, or with KEPT, which takes none;
:others, the snapshots other sessions had kept in between: agents at work
  in the same repository meanwhile.

A message sent while the agent was at work, and what a subagent hands back,
have a snapshot as a prompt has, under PROMPT's own id: they are of it, and
do not end it."
  (let* ((snapshots (or snapshots (vigil-snapshot-list root)))
         (rest (seq-drop-while
                (lambda (snapshot)
                  (not (and (equal (plist-get snapshot :event) "UserPromptSubmit")
                            (equal (plist-get snapshot :prompt) prompt))))
                snapshots)))
    (when rest
      (let* ((from (car rest))
             (session (plist-get from :session))
             (stopped nil) (next nil) (others nil) (pending nil))
        (cl-dolist (snapshot (cdr rest))
          (cond
           ((not (plist-get snapshot :session)))
           ((not (equal (plist-get snapshot :session) session))
            (push snapshot pending))
           ((equal (plist-get snapshot :event) "UserPromptSubmit")
            (unless (equal (plist-get snapshot :prompt) prompt)
              (setq next snapshot)
              (cl-return)))
           ((equal (plist-get snapshot :event) "Stop")
            (setq stopped snapshot
                  ;; What others did up to here is inside the window.
                  others (append pending others)
                  pending nil))))
        (cond
         (stopped (list :from from :to stopped :end 'stopped :others (nreverse others)))
         (next (list :from from :to next :end 'next-prompt
                     :others (nreverse (append pending others))))
         (t (list :from from :to (and (not kept) (vigil-snapshot-take root)) :end 'now
                  :others (nreverse (append pending others)))))))))

(defun vigil-snapshot-changes (root from to)
  "The files that differ between the commits FROM and TO of ROOT.
Each (STATUS . NAME): STATUS is git's letter, A for one that is new, M
changed, D gone."
  (let ((words (split-string
                (or (vigil-git root "diff" "--name-status" "--no-renames"
                                         "-z" from to "--")
                    "")
                "\0" t))
        found)
    (while (cdr words)
      (push (cons (pop words) (pop words)) found))
    (nreverse found)))

;;;; Who changed what

(defun vigil-snapshot-cause (history file prompt from to)
  "What is known to have changed FILE between the times FROM and TO.
Of HISTORY's repository; PROMPT is the id of the prompt asked about.  A
string: this prompt's edits, a command of it, another prompt's edits, or
that nothing is known."
  (let ((mine 0) (others nil) (wrote nil))
    (dolist (edit (vigil-history-edits history file))
      (cond ((equal (plist-get edit :prompt) prompt) (cl-incf mine))
            ((<= from (plist-get edit :time) (+ to 1))
             (cl-pushnew (or (plist-get edit :host) "another agent") others
                         :test #'equal))))
    (dolist (command (vigil-history-writes history file))
      (when (equal (plist-get command :prompt) prompt) (setq wrote t)))
    (let ((said (delq nil
                      (list (and (> mine 0)
                                 (format "%d edit%s of this prompt"
                                         mine (if (= mine 1) "" "s")))
                            (and wrote "a command of this prompt wrote it")
                            (and others
                                 (format "edited meanwhile by %s"
                                         (string-join (nreverse others) ", ")))))))
      (if said
          (string-join said ", ")
        "nothing known to have changed it"))))

(defun vigil-snapshot--summary (prompt window)
  "One line saying what the diff of WINDOW is: what changed after PROMPT.
PROMPT is a plist of the archive's, or one with only :prompt, its id."
  (let* ((to (plist-get window :to))
         (clock (lambda (snapshot)
                  (format-time-string "%H:%M" (plist-get snapshot :time))))
         (agent (plist-get (plist-get window :from) :agent))
         (others (delete-dups
                  (mapcar (lambda (snapshot)
                            (concat (or (plist-get snapshot :host) "an agent with no name")
                                    (if (plist-get snapshot :agent)
                                        (format " (%s)" (plist-get snapshot :agent))
                                      "")))
                          (plist-get window :others)))))
    (concat
     "Changed after "
     (if (plist-get prompt :text)
         (format "“%s”" (vigil-base-one-line (plist-get prompt :text) 60))
       (format "prompt %s" (plist-get prompt :prompt)))
     (format " (%s%s), " (funcall clock (plist-get window :from))
             (if agent (concat ", to " agent) ""))
     (pcase (plist-get window :end)
       ('stopped (format "until its agent stopped at %s" (funcall clock to)))
       ('next-prompt
        (format "until its next prompt at %s: the agent never said it stopped"
                (funcall clock to)))
       (_ "until now"))
     (if others
         (format ".  At work here meanwhile: %s" (string-join others ", "))
       ""))))

;;;; Which files, and in what order

(defvar vigil-snapshot--stats (make-hash-table :test #'equal)
  "What differs between two commits, by their repository and the two.
Two commits never differ otherwise than they did.")

(defun vigil-snapshot-stats (root a b)
  "The files that differ between the commits A and B of ROOT, and by how much.
Each (NAME ADDED REMOVED), lines, in git's order: by name.  The numbers are
nil for a file that is not text."
  (let ((key (list (expand-file-name root) a b)))
    (or (gethash key vigil-snapshot--stats)
        (when-let* ((text (vigil-git root "diff" "--numstat" "--no-renames" "-z"
                                     a b "--")))
          (let (found)
            (dolist (record (split-string text "\0" t))
              (pcase (split-string record "\t")
                (`(,added ,removed ,name)
                 (push (list name
                             (and (not (equal added "-")) (string-to-number added))
                             (and (not (equal removed "-")) (string-to-number removed)))
                       found))))
            (puthash key (nreverse found) vigil-snapshot--stats))))))

(defun vigil-snapshot-file-kind (file)
  "What kind of file FILE is, by its name: `tests', `docs' or `code'.
As vigil-purpose.el tells them apart: `vigil-purpose-test-files',
`vigil-purpose-doc-files'."
  (cond ((string-match-p vigil-purpose-test-files file) 'tests)
        ((string-match-p vigil-purpose-doc-files file) 'docs)
        (t 'code)))

(defun vigil-snapshot-own-p (history file prompt)
  "Whether PROMPT, a prompt's id, is known to have changed FILE.
By HISTORY, the archive's: an edit of it, or a command of it that wrote it."
  (or (cl-some (lambda (edit) (equal (plist-get edit :prompt) prompt))
               (vigil-history-edits history file))
      (cl-some (lambda (command) (equal (plist-get command :prompt) prompt))
               (vigil-history-writes history file))))

(defconst vigil-snapshot--narrowings
  '(("every file" . nil)
    ("code" . code)
    ("tests" . tests)
    ("documentation" . docs)
    ("what this prompt wrote" . own)
    ("what it is not known to have written" . others))
  "What a prompt's changes are narrowed to, as it is asked for and said.")

(defconst vigil-snapshot--orders
  '(("by name" . nil)
    ("code, then tests, then documentation" . kind)
    ("the most changed first" . lines))
  "The orders a prompt's files are shown in, as they are asked for and said.")

(defcustom vigil-snapshot-order nil
  "The order the files of a prompt's changes are first shown in.
Nil for git's own, by name; `kind' for code, then tests, then
documentation; `lines' for the most changed first."
  :type '(choice (const :tag "By name" nil)
                 (const :tag "Code, then tests, then documentation" kind)
                 (const :tag "The most changed first" lines)))

(defun vigil-snapshot--files (root step narrow order)
  "The files of STEP's changes in ROOT that are NARROW, in ORDER.
A cons (NAMES . ALL): their names, and how many differ in all."
  (let* ((stats (vigil-snapshot-stats root (plist-get step :a) (plist-get step :b)))
         (history (and (memq narrow '(own others)) (vigil-history root)))
         (prompt (plist-get step :prompt))
         (kept (seq-filter
                (lambda (stat)
                  (pcase narrow
                    ('nil t)
                    ('own (vigil-snapshot-own-p history (car stat) prompt))
                    ('others (not (vigil-snapshot-own-p history (car stat) prompt)))
                    (_ (eq (vigil-snapshot-file-kind (car stat)) narrow))))
                stats))
         (rank (lambda (stat)
                 (pcase (vigil-snapshot-file-kind (car stat))
                   ('code 0) ('tests 1) (_ 2))))
         (size (lambda (stat) (+ (or (nth 1 stat) 0) (or (nth 2 stat) 0))))
         (kept (pcase order
                 ('kind (sort (copy-sequence kept)
                              (lambda (a b) (< (funcall rank a) (funcall rank b)))))
                 ('lines (sort (copy-sequence kept)
                               (lambda (a b) (> (funcall size a) (funcall size b)))))
                 (_ kept))))
    (cons (mapcar #'car kept) (length stats))))

(defun vigil-snapshot--order-file (root names)
  "A file telling git to show NAMES, files of ROOT, in that order: its name.
Kept in the repository's own .git, one for each working tree, and written
over each time."
  (let ((file (expand-file-name
               "vigil-order"
               (string-trim (or (vigil-git root "rev-parse" "--absolute-git-dir")
                                (error "Not a repository: %s" root)))))
        (coding-system-for-write 'utf-8))
    (with-temp-file file
      (dolist (name names)
        ;; Each line is a pattern: these say what they are.
        (insert (replace-regexp-in-string "[][*?\\\\]" "\\\\\\&" name) "\n")))
    file))

;;;; The prompts, to step among

;; A step is a prompt and what changed after it: a plist.  :prompt, its id;
;; :text, what it said, where the archive has it; :time, when the snapshot
;; of it was kept; :host, its session's name, and :session, its agent's id
;; for it; :agent, the program.  Once it is known between which two commits
;; its changes are: :a and :b, the commits; :to-time, when the second was
;; made; :summary, a line saying what the changes are.  And, where going
;; to the prompt is another's to do, :visit, a function that goes there.

(defun vigil-snapshot--prompts (root &optional snapshots)
  "The prompts a snapshot of ROOT was kept for, newest first.
Each a prompt of the archive where it is there, and else a plist of its
:prompt; and each with :time, :host, :session and :agent as the snapshot
says them.  A prompt is listed once: a message sent while its agent was at
work has a snapshot under the same id, and is of it.  Of SNAPSHOTS, by
default all that are kept."
  (let ((history (vigil-history root))
        (seen (make-hash-table :test #'equal))
        found)
    (dolist (snapshot (or snapshots (vigil-snapshot-list root)))
      (when-let* (((equal (plist-get snapshot :event) "UserPromptSubmit"))
                  (id (plist-get snapshot :prompt))
                  ((not (gethash id seen))))
        (puthash id t seen)
        (let ((known (vigil-history-prompt history id)))
          (push (append (list :time (plist-get snapshot :time)
                              :host (or (plist-get snapshot :host)
                                        (plist-get known :host))
                              :session (plist-get snapshot :session)
                              :agent (plist-get snapshot :agent))
                        (or known (list :prompt id)))
                found))))
    found))

(defun vigil-snapshot--of (step)
  "Whose STEP is: its session's name, or its agent's id for it."
  (or (plist-get step :host) (plist-get step :session)))

(defun vigil-snapshot-steps (root &optional of snapshots)
  "The prompts a snapshot of ROOT was kept for, oldest first: steps.
With OF, a session's name or an agent's id for one, only those given to
it.  Of SNAPSHOTS, by default all that are kept."
  (let ((steps (nreverse (vigil-snapshot--prompts root snapshots))))
    (if of
        (seq-filter (lambda (step) (equal (vigil-snapshot--of step) of)) steps)
      steps)))

(defun vigil-snapshot--resolve (root step &optional snapshots kept)
  "STEP, a prompt given in ROOT, with the two commits its changes are between.
Nil where no snapshot was kept when it was given, or none ends it.  Of
SNAPSHOTS, by default all that are kept; with KEPT, none is taken now."
  (if (plist-get step :a)
      step
    (when-let* ((window (vigil-snapshot-window root (plist-get step :prompt)
                                               snapshots kept))
                (to (plist-get window :to)))
      (append (list :a (plist-get (plist-get window :from) :commit)
                    :b (plist-get to :commit)
                    :to-time (plist-get to :time)
                    :summary (vigil-snapshot--summary step window))
              step))))

;;;; Showing it

(defvar-local vigil-snapshot--shown nil
  "What this buffer shows: a prompt's changes, and the prompts it is among.
A plist: :root, the repository; :steps, the prompts, oldest first; :index,
which of them is shown; :narrow, what its files are narrowed to; :order,
the order they are in.")

(defun vigil-snapshot--called (alist value)
  "What ALIST, of words and what they mean, calls VALUE."
  (car (rassq value alist)))

(defun vigil-snapshot--heading (steps index step files narrow order)
  "One line saying what is shown: STEP, the INDEXth of STEPS, and how.
FILES is what `vigil-snapshot--files' says of it, NARROW and in ORDER."
  (concat (if (cdr steps) (format "%d/%d  " (1+ index) (length steps)) "")
          (plist-get step :summary)
          (if narrow
              (format ".  Only %s: %d of %d file%s"
                      (vigil-snapshot--called vigil-snapshot--narrowings narrow)
                      (length (car files)) (cdr files)
                      (if (= (cdr files) 1) "" "s"))
            "")
          (if order
              (format ".  In order: %s"
                      (vigil-snapshot--called vigil-snapshot--orders order))
            "")))

;; Defined below, with its keys.
(defvar vigil-snapshot-step-mode)

(defun vigil-snapshot--gone ()
  "This buffer shows a prompt's changes no more."
  (setq vigil-snapshot--shown nil)
  (vigil-snapshot-step-mode -1))

(defun vigil-snapshot--show-range (root step heading names narrow order)
  "Show STEP's changes in ROOT under HEADING: the files NAMES, in that order.
NARROW and ORDER say whether those are fewer than all, and not in git's
order.  Gives the buffer."
  (let* ((a (plist-get step :a))
         (b (plist-get step :b))
         (prompt (plist-get step :prompt))
         (history (and prompt (vigil-history root)))
         (causes (and prompt
                      (mapcar (lambda (name)
                                (cons name
                                      (vigil-snapshot-cause
                                       history name prompt
                                       (or (plist-get step :time) 0)
                                       (or (plist-get step :to-time) (float-time)))))
                              names)))
         (files (and narrow names))
         (args (and order
                    (list (concat "-O" (vigil-snapshot--order-file root names))))))
    (if (and vigil-snapshot-use-magit
             (require 'magit-diff nil t)
             (require 'vigil-magit nil t))
        (vigil-magit-show-range root (concat a ".." b) heading causes files args
                                #'vigil-snapshot--gone)
      (with-current-buffer (get-buffer-create "*vigil changes*")
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert heading "\n\n")
          (pcase-dolist (`(,name . ,cause) causes)
            (insert (format "  %s   %s\n" name cause)))
          (insert (if causes "\n" "")
                  (or (apply #'vigil-git root "diff" "--no-renames"
                             (append args (list a b "--") files))
                      ""))
          (goto-char (point-min)))
        (diff-mode)
        (setq buffer-read-only t
              default-directory root)
        (pop-to-buffer (current-buffer))
        (current-buffer)))))

(defun vigil-snapshot-show-steps (root steps index &optional narrow order quiet)
  "Show what changed in ROOT after the INDEXth of STEPS, prompts given in it.
Of its files those that are NARROW, one of `vigil-snapshot--narrowings',
in ORDER, one of `vigil-snapshot--orders'.  The buffer it is shown in
steps among STEPS: see `vigil-snapshot-step-mode'.  Gives that buffer; or
nil where there is nothing to show, having said so unless QUIET."
  (let* ((step (vigil-snapshot--resolve root (nth index steps)))
         (files (and step (vigil-snapshot--files root step narrow order)))
         (say (lambda (&rest words)
                (unless quiet (apply #'message words))
                nil)))
    (cond
     ((null step) (funcall say "No snapshot was kept of this prompt"))
     ((zerop (cdr files)) (funcall say "%s: nothing" (plist-get step :summary)))
     ((null (car files))
      (funcall say "%s: nothing of %s" (plist-get step :summary)
               (vigil-snapshot--called vigil-snapshot--narrowings narrow)))
     (t
      (let* ((steps (append (take index steps) (list step) (nthcdr (1+ index) steps)))
             (buffer (vigil-snapshot--show-range
                      root step
                      (vigil-snapshot--heading steps index step files narrow order)
                      (car files) narrow order)))
        (with-current-buffer buffer
          (let ((new (not vigil-snapshot-step-mode)))
            (setq vigil-snapshot--shown
                  (list :root root :steps steps :index index
                        :narrow narrow :order order))
            (vigil-snapshot-step-mode 1)
            (when (and new (not quiet))
              (message "%s"
                       (substitute-command-keys
                        "\\<vigil-snapshot-step-mode-map>\\[vigil-snapshot-next] and \\[vigil-snapshot-previous] step by prompt, \\[vigil-snapshot-narrow] narrows, \\[vigil-snapshot-order-by] orders, \\[vigil-snapshot-visit-prompt] goes to the prompt, \\[vigil-snapshot-log-here] lists them")))))
        buffer)))))

(defun vigil-snapshot--show-archive (root prompt)

  "Show what the archive has of what PROMPT changed in ROOT: its edits.
For a prompt no snapshot was kept of.  Gives the buffer, or nil where the
archive has nothing either."
  (let* ((history (vigil-history root))
         (id (plist-get prompt :prompt))
         (edits (vigil-history-prompt-edits history id))
         (writes (vigil-history-prompt-writes history id)))
    (when (or edits writes)
      (with-current-buffer (get-buffer-create "*vigil changes*")
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert (propertize
                   (if (plist-get prompt :text)
                       (format "After “%s”"
                               (vigil-base-one-line (plist-get prompt :text) 70))
                     (format "After prompt %s" id))
                   'face 'bold)
                  "\n\n"
                  (propertize
                   (concat "No snapshot was kept when this prompt was given, so this is not a diff:\n"
                           "it is the lines the agent's edits added, as the archive has them.  Lines\n"
                           "taken out are not kept there, nor is what its commands changed.\n")
                   'face 'shadow))
          (pcase-dolist (`(,file . ,edit) edits)
            (insert "\n"
                    (propertize file 'face 'bold)
                    (propertize (format "   %s, %s, %d out"
                                        (or (plist-get edit :tool) "edit")
                                        (format-time-string "%Y-%m-%d %H:%M"
                                                            (plist-get edit :time))
                                        (or (plist-get edit :removed) 0))
                                'face 'shadow)
                    "\n")
            (dolist (line (plist-get edit :added))
              (insert (propertize (concat "+" line) 'face 'diff-added) "\n")))
          (when writes
            (insert "\n" (propertize "Commands of it that seem to have written files"
                                     'face 'bold)
                    "\n")
            (pcase-dolist (`(,file . ,command) writes)
              (insert (format "  %s  ←  $ %s\n" file
                              (vigil-base-one-line (plist-get command :command) 90)))))
          (goto-char (point-min)))
        (special-mode)
        (setq default-directory root)
        (display-buffer (current-buffer))
        (current-buffer)))))

(defun vigil-snapshot-show (root prompt)
  "Show what changed in the repository at ROOT after PROMPT.
PROMPT is a prompt of the archive, a plist with :prompt, its id; or the id.
The buffer it is shown in steps among the prompts given to the same
session: see `vigil-snapshot-step-mode'.  Gives that buffer, or nil where
there is nothing to show."
  (let* ((prompt (if (stringp prompt) (list :prompt prompt) prompt))
         (id (plist-get prompt :prompt))
         (snapshots (vigil-snapshot-list root))
         (all (vigil-snapshot-steps root nil snapshots))
         (own (cl-find id all :key (lambda (step) (plist-get step :prompt))
                       :test #'equal))
         (steps (and own (vigil-snapshot-steps root (vigil-snapshot--of own) snapshots)))
         (index (and own (cl-position id steps
                                      :key (lambda (step) (plist-get step :prompt))
                                      :test #'equal))))
    (cond
     ((null own)
      (or (vigil-snapshot--show-archive root prompt)
          (progn (message "No snapshot was kept of this prompt, and the archive has no edit of it")
                 nil)))
     ((null (vigil-snapshot--resolve root own snapshots))
      (user-error "No snapshot of how things are now could be taken"))
     (t (vigil-snapshot-show-steps root steps index nil vigil-snapshot-order)))))

;;;; Stepping, narrowing, ordering

(defun vigil-snapshot--here ()
  "What this buffer shows of a prompt's changes, or an error."
  (or vigil-snapshot--shown
      (user-error "This buffer does not show what changed after a prompt")))

(defun vigil-snapshot--again (index narrow order)
  "Show the INDEXth of this buffer's prompts, NARROW and in ORDER.
Gives the buffer, or nil where there is nothing of it to show."
  (let ((shown (vigil-snapshot--here)))
    (vigil-snapshot-show-steps (plist-get shown :root) (plist-get shown :steps)
                               index narrow order t)))

(defun vigil-snapshot-next (&optional backward)
  "Show what changed after the next prompt; the one before, with BACKWARD.
The next after which something changed, of what the files are narrowed to:
the prompts in between are passed over, and said to be."
  (interactive)
  (let* ((shown (vigil-snapshot--here))
         (steps (plist-get shown :steps))
         (narrow (plist-get shown :narrow))
         (order (plist-get shown :order))
         (index (plist-get shown :index))
         (passed 0)
         (found nil))
    (while (and (not found)
                (setq index (+ index (if backward -1 1)))
                (<= 0 index) (< index (length steps)))
      (if (vigil-snapshot--again index narrow order)
          (setq found t)
        (cl-incf passed)))
    (cond
     ((not found)
      (user-error "No %s prompt changed %s"
                  (if backward "earlier" "later")
                  (if narrow
                      (vigil-snapshot--called vigil-snapshot--narrowings narrow)
                    "anything")))
     ((> passed 0)
      (message "Passed over %d prompt%s that changed %s"
               passed (if (= passed 1) "" "s")
               (if narrow
                   (concat "nothing of "
                           (vigil-snapshot--called vigil-snapshot--narrowings narrow))
                 "nothing"))))))

(defun vigil-snapshot-previous ()
  "Show what changed after the prompt before this one."
  (interactive)
  (vigil-snapshot-next t))

(defun vigil-snapshot--ask (prompt alist now)
  "Ask, with PROMPT, for one of ALIST's words; give what it means.
NOW is what is meant now: the one after it is offered first."
  (let* ((words (mapcar #'car alist))
         (after (cdr (member (vigil-snapshot--called alist now) words)))
         (table (lambda (string predicate action)
                  (if (eq action 'metadata)
                      '(metadata (display-sort-function . identity)
                                 (cycle-sort-function . identity))
                    (complete-with-action action words string predicate)))))
    (cdr (assoc (completing-read prompt table nil t nil nil
                                 (or (car after) (car words)))
                alist))))

(defun vigil-snapshot-narrow (to)
  "Narrow the changes shown to the files that are TO, or widen to every one.
TO is nil, or `code', `tests', `docs', by the files' names; `own', those
this prompt's edits or commands are known to have written; `others', the
rest.  Stepping to another prompt keeps it."
  (interactive
   (list (vigil-snapshot--ask "Show: " vigil-snapshot--narrowings
                              (plist-get (vigil-snapshot--here) :narrow))))
  (let ((shown (vigil-snapshot--here)))
    (unless (vigil-snapshot--again (plist-get shown :index) to
                                   (plist-get shown :order))
      (user-error "Nothing of %s changed after this prompt"
                  (vigil-snapshot--called vigil-snapshot--narrowings to)))))

(defun vigil-snapshot-order-by (order)
  "Show the files of the changes in ORDER.
ORDER is nil, by name; `kind', code, then tests, then documentation; or
`lines', the most changed first.  Stepping to another prompt keeps it."
  (interactive
   (list (vigil-snapshot--ask "Files in order: " vigil-snapshot--orders
                              (plist-get (vigil-snapshot--here) :order))))
  (let ((shown (vigil-snapshot--here)))
    (vigil-snapshot--again (plist-get shown :index) (plist-get shown :narrow) order)))

;; A session's buffer is vigil-status.el's, loaded when a prompt is first
;; gone to.
(declare-function vigil-status-goto-prompt "vigil-status")

(defun vigil-snapshot--visit (step)
  "Go to the prompt STEP is, in its session's buffer."
  (let ((visit (plist-get step :visit))
        (host (plist-get step :host)))
    (cond
     (visit (funcall visit))
     ((null host)
      (user-error "Which session this prompt was given to is not known"))
     ((not (require 'vigil-status nil t))
      (user-error "A session is shown by vigil-status.el, which could not be loaded"))
     (t (vigil-status-goto-prompt host (plist-get step :time))))))

(defun vigil-snapshot-visit-prompt ()
  "Go to the prompt whose changes are shown, in its session's buffer."
  (interactive)
  (let ((shown (vigil-snapshot--here)))
    (vigil-snapshot--visit (nth (plist-get shown :index) (plist-get shown :steps)))))

(defun vigil-snapshot-log-here ()
  "List the prompts given to the session whose changes are shown.
At the one shown."
  (interactive)
  (let* ((shown (vigil-snapshot--here))
         (step (nth (plist-get shown :index) (plist-get shown :steps))))
    (vigil-snapshot-log (plist-get shown :root) (vigil-snapshot--of step)
                        (plist-get step :prompt))))

;; The call that wrote a hunk is Magit's hunk, and vigil-magit.el's to find.
(autoload 'vigil-magit-inspect-call "vigil-magit" nil t)

(defvar vigil-snapshot-step-mode-map (make-sparse-keymap)
  "Keys of a buffer showing what changed after a prompt.
None of them is Magit's.")

;; Set each time the file is loaded, so that loading it again gives a
;; buffer already open the keys as they are now.
(define-key vigil-snapshot-step-mode-map (kbd "]") #'vigil-snapshot-next)
(define-key vigil-snapshot-step-mode-map (kbd "[") #'vigil-snapshot-previous)
(define-key vigil-snapshot-step-mode-map (kbd "/") #'vigil-snapshot-narrow)
(define-key vigil-snapshot-step-mode-map (kbd "=") #'vigil-snapshot-order-by)
(define-key vigil-snapshot-step-mode-map (kbd ".") #'vigil-snapshot-visit-prompt)
(define-key vigil-snapshot-step-mode-map (kbd ",") #'vigil-snapshot-log-here)
(define-key vigil-snapshot-step-mode-map (kbd ";") #'vigil-magit-inspect-call)

(define-minor-mode vigil-snapshot-step-mode
  "In a buffer showing what changed after a prompt: step, narrow and order.
The buffer is Magit's diff, or a plain one, and is one prompt of several:
those given to its session, or those of the list it was opened from.

\\{vigil-snapshot-step-mode-map}"
  :lighter " Prompts"
  :keymap vigil-snapshot-step-mode-map)

;;;; The prompts of a repository, as a log

(defcustom vigil-snapshot-log-most 200
  "How many prompts the list of a repository's prompts shows, the newest."
  :type 'natnum)

(defvar-local vigil-snapshot-log--root nil "The repository this list is of.")
(defvar-local vigil-snapshot-log--of nil
  "The session this list is narrowed to, or nil for every one.")
(defvar-local vigil-snapshot-log--steps nil
  "The prompts listed, oldest first: a row's id is its place among them.")

(defun vigil-snapshot-log--entries ()
  "Set `tabulated-list-entries' from the snapshots, the newest prompt first."
  (let* ((root vigil-snapshot-log--root)
         (snapshots (vigil-snapshot-list root))
         (steps (last (vigil-snapshot-steps root vigil-snapshot-log--of snapshots)
                      vigil-snapshot-log-most))
         (index -1)
         entries)
    (dolist (step steps)
      (let* ((resolved (vigil-snapshot--resolve root step snapshots t))
             (stats (and resolved
                         (vigil-snapshot-stats root (plist-get resolved :a)
                                               (plist-get resolved :b))))
             (added (apply #'+ (mapcar (lambda (stat) (or (nth 1 stat) 0)) stats)))
             (removed (apply #'+ (mapcar (lambda (stat) (or (nth 2 stat) 0)) stats)))
             (cell (lambda (count format face)
                     (vigil-base-number
                      (cond ((null resolved) (propertize "…" 'face 'shadow))
                            ((zerop count) (propertize "·" 'face 'shadow))
                            (t (propertize (format format count) 'face face)))
                      (if resolved count -1)))))
        (push (list (cl-incf index)
                    (vector (vigil-base-number
                             (format-time-string "%m-%d %H:%M" (plist-get step :time))
                             (plist-get step :time))
                            (or (plist-get step :host) "-")
                            (funcall cell (length stats) "%d" 'default)
                            (funcall cell added "+%d" 'success)
                            (funcall cell removed "-%d" 'error)
                            (if (plist-get step :text)
                                (vigil-base-one-line (plist-get step :text) 200)
                              (propertize (format "prompt %s" (plist-get step :prompt))
                                          'face 'shadow))))
              entries)))
    (setq vigil-snapshot-log--steps steps
          tabulated-list-entries entries)))

(defun vigil-snapshot-log--step ()
  "The place of the prompt at point among those listed, or an error."
  (or (tabulated-list-get-id) (user-error "No prompt here")))

(defun vigil-snapshot-log-show ()
  "Show what changed after the prompt at point.
The buffer it is shown in steps among the prompts listed."
  (interactive)
  (vigil-snapshot-show-steps vigil-snapshot-log--root vigil-snapshot-log--steps
                             (vigil-snapshot-log--step) nil vigil-snapshot-order))

(defun vigil-snapshot-log-show-beside ()
  "Show what changed after the prompt at point, and stay in the list."
  (interactive)
  (let ((window (selected-window)))
    (vigil-snapshot-log-show)
    (when (window-live-p window) (select-window window))))

(defun vigil-snapshot-log-visit-prompt ()
  "Go to the prompt at point, in its session's buffer."
  (interactive)
  (vigil-snapshot--visit (nth (vigil-snapshot-log--step) vigil-snapshot-log--steps)))

(defun vigil-snapshot-log-narrow (of)
  "List only the prompts given to the session OF; every one, with nil."
  (interactive
   (let* ((every "every session")
          (sessions (delete-dups
                     (delq nil (mapcar #'vigil-snapshot--of
                                       (vigil-snapshot-steps vigil-snapshot-log--root)))))
          (choice (completing-read "Prompts given to: " (cons every (nreverse sessions))
                                   nil t)))
     (list (and (not (equal choice every)) choice))))
  (setq vigil-snapshot-log--of of)
  (tabulated-list-revert))

(defvar vigil-snapshot-log-mode-map (make-sparse-keymap)
  "Keys of the list of a repository's prompts.")

(set-keymap-parent vigil-snapshot-log-mode-map tabulated-list-mode-map)
(define-key vigil-snapshot-log-mode-map (kbd "RET") #'vigil-snapshot-log-show)
(define-key vigil-snapshot-log-mode-map (kbd "d") #'vigil-snapshot-log-show)
(define-key vigil-snapshot-log-mode-map (kbd "SPC") #'vigil-snapshot-log-show-beside)
(define-key vigil-snapshot-log-mode-map (kbd ".") #'vigil-snapshot-log-visit-prompt)
(define-key vigil-snapshot-log-mode-map (kbd "/") #'vigil-snapshot-log-narrow)

(define-derived-mode vigil-snapshot-log-mode tabulated-list-mode "Prompts"
  "The prompts given in a repository, the newest first, as a log of commits is.
Each with when, to which session, and what changed after it: how many
files, how many lines in and out.  A column's heading sorts by it.
\\{vigil-snapshot-log-mode-map}"
  (setq tabulated-list-format
        `[("When" 11 ,(vigil-base-by-number 0))
          ("Session" 18 t)
          ("Files" 5 ,(vigil-base-by-number 2) :right-align t)
          ("In" 6 ,(vigil-base-by-number 3) :right-align t)
          ("Out" 6 ,(vigil-base-by-number 4) :right-align t)
          ("Prompt" 0 nil)]
        tabulated-list-padding 1
        tabulated-list-sort-key nil)
  (add-hook 'tabulated-list-revert-hook #'vigil-snapshot-log--entries nil t)
  (tabulated-list-init-header))

;;;###autoload
(defun vigil-snapshot-log (&optional directory of prompt)
  "List the prompts given in DIRECTORY's repository, and what changed after each.
By default this buffer's.  With OF, a session's name, only those given to
it; with PROMPT, a prompt's id, at that one.  Gives the buffer."
  (interactive)
  (let* ((root (or (vigil-git-root directory) (user-error "Not in a repository")))
         (buffer (get-buffer-create
                  (format "*vigil prompts: %s*"
                          (file-name-nondirectory (directory-file-name root))))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'vigil-snapshot-log-mode)
        (vigil-snapshot-log-mode))
      (setq default-directory root
            vigil-snapshot-log--root root
            vigil-snapshot-log--of of)
      (vigil-snapshot-log--entries)
      (unless tabulated-list-entries
        (user-error "No snapshot is kept of %s: see `vigil snapshots on'"
                    (abbreviate-file-name root)))
      (tabulated-list-print t))
    (pop-to-buffer buffer)
    ;; Once it shows: a window keeps its own place in a buffer.
    (goto-char (point-min))
    (when-let* ((index (and prompt
                            (cl-position prompt vigil-snapshot-log--steps
                                         :key (lambda (step) (plist-get step :prompt))
                                         :test #'equal))))
      (while (and (not (eobp)) (not (eql (tabulated-list-get-id) index)))
        (forward-line 1))
      (when (eobp) (goto-char (point-min))))
    buffer))

;;;; Commands

;;;###autoload
(defun vigil-snapshot-latest (&optional directory)
  "Show what changed after the last prompt given in DIRECTORY's repository.
By default this buffer's."
  (interactive)
  (let* ((root (or (vigil-git-root directory) (user-error "Not in a repository")))
         (prompt (or (car (vigil-snapshot--prompts root))
                     (user-error "No snapshot is kept of %s: see `vigil snapshots on'"
                                 (abbreviate-file-name root)))))
    (vigil-snapshot-show root prompt)))

;;;###autoload
(defun vigil-snapshot-changes-after (&optional directory)
  "Choose a prompt given in DIRECTORY's repository, and show what changed after.
Of the prompts a snapshot was kept for, newest first."
  (interactive)
  (let* ((root (or (vigil-git-root directory) (user-error "Not in a repository")))
         (prompts (or (vigil-snapshot--prompts root)
                      (user-error "No snapshot is kept of %s: see `vigil snapshots on'"
                                  (abbreviate-file-name root))))
         (choices (mapcar (lambda (prompt)
                            (cons (format "%s  %s"
                                          (format-time-string "%m-%d %H:%M"
                                                              (plist-get prompt :time))
                                          (if (plist-get prompt :text)
                                              (vigil-base-one-line (plist-get prompt :text) 90)
                                            (plist-get prompt :prompt)))
                                  prompt))
                          prompts))
         (table (lambda (string predicate action)
                  (if (eq action 'metadata)
                      ;; As they are: newest first.
                      '(metadata (display-sort-function . identity)
                                 (cycle-sort-function . identity))
                    (complete-with-action action choices string predicate))))
         (choice (completing-read "What changed after: " table nil t)))
    (vigil-snapshot-show root (cdr (assoc choice choices)))))

(provide 'vigil-snapshot)
;;; vigil-snapshot.el ends here
