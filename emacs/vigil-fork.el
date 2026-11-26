;;; vigil-fork.el --- Another conversation, from a point of one -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, processes

;;; Commentary:

;; A fork is a conversation of its own that knows what another knew at one
;; point of it, and nothing after: just before a prompt, to ask something
;; else in its place, or just after a reply, to go on another way.  The one
;; it is forked from is left as it was.
;;
;;   (vigil-fork-start ...)   make one, and have an agent opened on it
;;   (vigil-fork-ask ...)     ask one question of one, and show the answer
;;   (vigil-fork-origin S)    what the session S was forked from, if it was
;;
;; `K' and `Q' in a session's buffer (vigil-status.el) are the first two, of
;; the prompt at point.
;;
;; A fork has two halves.
;;
;; The code is vigil's to make, whatever the agent: a git worktree of its
;; own, on a branch of its own, with the files as the snapshot vigil kept at
;; the point has them, what was not committed then not committed now.
;;
;; The conversation is the agent's program's to make, and how much of it
;; the fork carries is chosen:
;;
;;   whole     every message up to the point, as it was said
;;   summary   the same, summarized by the agent as the fork is made: a
;;             long conversation made light
;;   digest    what vigil has of it -- each prompt, and the reply that ended
;;             its turn -- given to a new conversation as its first prompt
;;
;; Each program that can be forked is in `vigil-fork-harnesses', with the
;; ways it has of making one, tried in turn until one does: so a way a
;; program no longer has costs that way and not the fork.  Claude Code is
;; resumed up to the point and forked, by the message to stop after
;; (`--resume-session-at', which `claude --help' does not list) or, where
;; the conversation has been summarized since and its messages before the
;; summary are in its file and no longer in it, by a copy of the file up to
;; the point.  A digest needs nothing of the program but that it takes a
;; prompt, and is the last way of every one: pi has no other.
;;
;; The run that makes a fork prints and ends, and reports to vigil under a
;; name of the fork's own: the session's, and its branch's.  What opens an
;; agent on it afterwards is `vigil-fork-launch-function''s to say, which
;; here knows no way but to put the command that does in the kill ring:
;; whatever starts agents (coterie, say) adds its own way to it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vigil-base)
(require 'vigil-git)
(require 'vigil-survey)
(require 'vigil-ui)

;;;; Options

(defcustom vigil-fork-worktrees ".worktrees"
  "The directory of a repository a fork's worktree is made in, by its branch."
  :type 'string :group 'vigil)

(defcustom vigil-fork-copy-files nil
  "Files of a repository to copy into a fork's worktree, where they exist.
Names from the repository's top, of files git ignores and the work needs:
\".env\", say.  A snapshot has only what git does not ignore."
  :type '(repeat string) :group 'vigil)

(defcustom vigil-fork-note
  "This conversation is a fork, made with vigil: it was copied from another \
up to this point, and what was said there afterwards is not known here.%s"
  "What a fork is told when it is made.
%s is where it says what became of the code."
  :type 'string :group 'vigil)

(defcustom vigil-fork-digest-limit 60000
  "The most characters of a conversation a digest of it has.
The last turns are whole; of those before, only what was asked."
  :type 'integer :group 'vigil)

(defcustom vigil-fork-ask-tools "Read,Grep,Glob"
  "The tools a question asked of a Claude Code fork may be answered with.
As `claude --allowedTools' takes them; nil for none."
  :type '(choice (const nil) string) :group 'vigil)

(defcustom vigil-fork-launch-function #'vigil-fork-launch
  "What opens an agent on a fork: a function of one argument, a plist.
:id, the conversation's; :command, the words that take it up; :name, what
the fork reports to vigil as; :agent, its program's name in
`vigil-fork-harnesses'; :directory, where it is to work; :root, the
repository; :branch, the fork's own, or nil where it has no worktree;
:host, the session it was forked from.

Whatever starts agents adds its own way with `add-function', and gives
non-nil where it has opened one."
  :type 'function :group 'vigil)

;;;; The programs that can be forked

(defcustom vigil-fork-harnesses
  '(("claude" :program "claude"
     :ways vigil-fork--claude-ways
     :resume vigil-fork--claude-resume)
    ("pi" :program "pi"
     :ways vigil-fork--pi-ways
     :resume vigil-fork--pi-resume))
  "The programs whose conversations are forked, each by its name in a report.
Each a plist:

:program  what is run.
:ways     a function of (POINT HOW PROMPT ASKING) giving the ways there are
          of making the fork, the best first: each a plist with :arguments,
          what the program is run with; :how, what the fork then carries,
          `whole', `summary' or `digest'; :id, the fork's conversation
          where it is this that names it; :read, a function of what the
          program printed giving (ID . ANSWER), or nil if that is no
          answer; and :delete, a file to delete after.  POINT is as
          `vigil-fork-point' gives one, HOW what is asked for, PROMPT what
          the fork is to be told, and ASKING non-nil where PROMPT is a
          question to answer.
:resume   a function of a conversation's id giving the words that take it
          up, to work with a person."
  :type '(alist :key-type string :value-type plist) :group 'vigil)

(defun vigil-fork--harness (point)
  "The program POINT's conversation is of, as `vigil-fork-harnesses' has it."
  (or (assoc (plist-get point :agent) vigil-fork-harnesses)
      (user-error "No way is known of forking a conversation of %s"
                  (plist-get point :agent))))

(defun vigil-fork--uuid ()
  "An id nothing else has."
  (let ((hex (secure-hash 'sha256 (format "%s%s%s" (float-time) (random) (emacs-pid)))))
    (format "%s-%s-4%s-a%s-%s" (substring hex 0 8) (substring hex 8 12)
            (substring hex 13 16) (substring hex 17 20) (substring hex 20 32))))

;;;; The point, in the conversation's file

(defun vigil-fork--entries (file)
  "The entries of FILE, a Claude Code conversation, that are of its chain.
Each (LINE UUID TYPE PROMPT BOUNDARY TOKENS): which line of the file,
counting from 1; its id; \"user\", \"assistant\" or another type; the id of
the prompt it was said under, for what the user's side said; whether it is
where the conversation was summarized; and, for what the agent said, how
many tokens the conversation was then.  A subagent's are not among them."
  (let (found (line 0))
    (with-temp-buffer
      (let ((coding-system-for-read 'utf-8))
        (insert-file-contents file))
      (goto-char (point-min))
      (while (not (eobp))
        (setq line (1+ line))
        (let ((end (line-end-position)))
          ;; Most of a conversation's file is not its messages.
          (when (save-excursion (search-forward "\"uuid\"" end t))
            (when-let* ((entry (ignore-errors
                                 (json-parse-string
                                  (buffer-substring-no-properties (point) end)
                                  :object-type 'alist :null-object nil
                                  :false-object nil)))
                        (uuid (alist-get 'uuid entry))
                        ((stringp uuid))
                        ((not (alist-get 'isSidechain entry))))
              (push (list line uuid (alist-get 'type entry)
                          (alist-get 'promptId entry)
                          (equal (alist-get 'subtype entry) "compact_boundary")
                          (when-let* ((message (alist-get 'message entry))
                                      ((consp message))
                                      (usage (alist-get 'usage message))
                                      ((consp usage)))
                            (apply #'+ (mapcar (lambda (key)
                                                 (let ((count (alist-get key usage)))
                                                   (if (integerp count) count 0)))
                                               '(input_tokens cache_read_input_tokens
                                                 cache_creation_input_tokens
                                                 output_tokens)))))
                    found))))
        (forward-line 1)))
    (nreverse found)))

(defun vigil-fork--cut (entries prompt next where)
  "Where a fork of a conversation with ENTRIES stops: a plist, or nil.
PROMPT is the id of the prompt of the turn the point is at, NEXT that of
the turn after it, if there is one, and WHERE is `before' the prompt or
`after' the turn's reply.  :uuid, the last entry the fork has, the agent's
last word before the point; :line, where that is in the file; :summarized,
whether the conversation was summarized after it; :tokens, how many the
conversation was there, where its file says.  Nil where the fork has
nothing: the point is before the first prompt.  An error where the turn is
not in the conversation."
  (let* ((at (lambda (id)
               (and id (cl-position id entries :key #'cadddr :test #'equal))))
         (start (or (funcall at prompt)
                    (error "The prompt is not in the conversation's file")))
         (end (pcase where
                ('before start)
                ('after (or (funcall at next) (length entries)))
                (_ (error "A fork is made before a prompt or after a reply"))))
         (last (cl-find "assistant" (seq-take entries end)
                        :key #'caddr :test #'equal :from-end t)))
    (when last
      (list :uuid (cadr last) :line (car last) :tokens (nth 5 last)
            :summarized (and (cl-some (lambda (entry)
                                        (and (nth 4 entry) (> (car entry) (car last))))
                                      entries)
                             t)))))

(defun vigil-fork--copy (file line)
  "Copy FILE up to and with its line LINE into a file of its own: its name."
  (let ((copy (make-temp-file "vigil-fork-" nil ".jsonl"))
        (coding-system-for-read 'no-conversion)
        (coding-system-for-write 'no-conversion))
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally file)
      (goto-char (point-min))
      (forward-line line)
      (write-region (point-min) (point) copy nil 'silent))
    copy))

(defun vigil-fork-point (session turns index where)
  "The point of SESSION a fork is made at: a plist.
TURNS are its turns, as `vigil-status-turns' gives them, INDEX that of the
turn the point is at, and WHERE `before' its prompt or `after' its reply.

:host, SESSION; :turn, INDEX; :where; :agent, the name of the program the
conversation is of; :conversation, its id, and :transcript, its file, where
it has one that can be read; :cut, as `vigil-fork--cut' gives it, where the
file says; :said, the turns the fork knows, the last last; :directory,
where the agent worked."
  (let* ((directory (or (vigil-survey--directory session)
                        (user-error "No session is named %s" session)))
         (turn (or (cl-find index turns :key (lambda (turn) (plist-get turn :index)))
                   (user-error "%s has no prompt %s" session index)))
         (next (cl-find (1+ index) turns :key (lambda (turn) (plist-get turn :index))))
         (report (lambda (turn)
                   (and turn
                        (vigil-base-json-file
                         (expand-file-name
                          (vigil-survey-step-id (plist-get turn :prompt))
                          directory)))))
         (here (or (funcall report turn)
                   (user-error "The report of that prompt is gone")))
         (agent (if (equal (alist-get 'agent here) "pi") "pi" "claude"))
         (transcript (alist-get 'transcript_path here))
         (transcript (and (stringp transcript) (file-readable-p transcript) transcript)))
    (list :host session :turn index :where where :agent agent
          :conversation (alist-get 'session_id here)
          :transcript transcript
          ;; Where the file cannot be read as Claude Code's, there is still
          ;; what vigil has of the conversation.
          :cut (and transcript (equal agent "claude")
                    (ignore-errors
                      (vigil-fork--cut (vigil-fork--entries transcript)
                                       (alist-get 'prompt_id here)
                                       (alist-get 'prompt_id (funcall report next))
                                       where)))
          :said (seq-filter (lambda (other)
                              (if (eq where 'before)
                                  (< (plist-get other :index) index)
                                (<= (plist-get other :index) index)))
                            turns)
          :directory (alist-get 'cwd here))))

(defun vigil-fork-empty-p (point)
  "Whether a fork at POINT would know nothing: it is before the first prompt."
  (null (plist-get point :said)))

;;;; What vigil has of a conversation

(defun vigil-fork-digest (point)
  "What vigil has of the conversation up to POINT, as text.
Each prompt and the reply that ended its turn, the last turns whole; of
those before, once `vigil-fork-digest-limit' is reached, what was asked
alone, in a line."
  (let ((room vigil-fork-digest-limit) whole short)
    (dolist (turn (reverse (plist-get point :said)))
      (let* ((asked (or (vigil-survey-step-text (plist-get turn :prompt)) ""))
             (reply (plist-get turn :reply))
             (text (format "## Prompt %d\n\n%s\n\n### Reply\n\n%s\n"
                           (plist-get turn :index) (string-trim asked)
                           (if reply
                               (string-trim (or (vigil-survey-step-text reply) ""))
                             "(none was given)"))))
        (if (and (null short) (<= (length text) room))
            (progn (push text whole) (setq room (- room (length text))))
          (push (format "- Prompt %d: %s" (plist-get turn :index)
                        (or (vigil-survey--line asked 200) ""))
                short))))
    (concat
     "This is a digest, made by vigil from its records, of an earlier conversation \
that this one takes up: what the user asked, and the reply that ended each turn.  \
What the agent read and ran in between is not in it.\n\n"
     (if short
         (concat "Asked before what follows, in order:\n\n"
                 (string-join short "\n") "\n\n")
       "")
     (string-join whole "\n"))))

;;;; The ways Claude Code and pi have

(defun vigil-fork--claude-read (text)
  "The fork Claude Code made, of what it printed as TEXT: (ID . ANSWER), or nil."
  (when-let* ((start (string-match "^{" text))
              (result (ignore-errors
                        (json-parse-string (substring text start)
                                           :object-type 'alist :null-object nil
                                           :false-object nil)))
              (id (alist-get 'session_id result))
              ((stringp id))
              ((not (alist-get 'is_error result))))
    (cons id (or (alist-get 'result result) ""))))

(defun vigil-fork--claude-ways (point how prompt asking)
  "The ways Claude Code has of forking at POINT, carrying HOW, told PROMPT.
With ASKING, PROMPT is a question it answers, reading with
`vigil-fork-ask-tools'."
  (let* ((cut (plist-get point :cut))
         (more (if asking
                   (and vigil-fork-ask-tools (list "--allowedTools" vigil-fork-ask-tools))
                 (list "--max-turns" "1")))
         (said (pcase how
                 ;; Summarized as it is forked, the summary told what it is.
                 ('summary (concat "/compact " prompt))
                 (_ prompt)))
         (way (lambda (how prompt &rest resume)
                (list :how how :read #'vigil-fork--claude-read
                      :arguments (append (list "-p" prompt "--output-format" "json")
                                         resume more)))))
    (delq nil
          (list
           ;; By the message to stop after: where it is still of the conversation.
           (and cut (not (eq how 'digest)) (not (plist-get cut :summarized))
                (funcall way how said "--resume" (plist-get point :conversation)
                         "--resume-session-at" (plist-get cut :uuid) "--fork-session"))
           ;; By a copy of its file up to there.
           (and cut (not (eq how 'digest))
                (let ((copy (vigil-fork--copy (plist-get point :transcript)
                                              (plist-get cut :line))))
                  (append (funcall way how said "--resume" copy "--fork-session")
                          (list :delete copy))))
           ;; By what vigil has of it.
           (funcall way 'digest (concat (vigil-fork-digest point) "\n\n" prompt))))))

(defun vigil-fork--claude-resume (id)
  "The words that take up the Claude Code conversation ID."
  (list (plist-get (cdr (assoc "claude" vigil-fork-harnesses)) :program) "--resume" id))

(defun vigil-fork--pi-ways (point _how prompt _asking)
  "The way pi has of forking at POINT, told PROMPT: a digest, in a new session."
  (let ((id (vigil-fork--uuid)))
    (list (list :how 'digest :id id
                :read (lambda (text) (cons id (string-trim text)))
                :arguments (list "-p" "--session-id" id
                                 (concat (vigil-fork-digest point) "\n\n" prompt))))))

(defun vigil-fork--pi-resume (id)
  "The words that take up the pi conversation ID."
  (list (plist-get (cdr (assoc "pi" vigil-fork-harnesses)) :program) "--session" id))

;;;; Running one, way after way

(defun vigil-fork--closed (process)
  "PROCESS, told that nothing more will be said to it."
  (ignore-errors (process-send-eof process))
  process)

(defun vigil-fork--run (point directory name ways done)
  "Make a fork at POINT in DIRECTORY, by the first of WAYS that does.
It reports to vigil as NAME.  DONE is called at the end with (ID . ANSWER)
and the way that made it; or with nil and, as text, what the last way
printed.  Gives the first process."
  (let* ((harness (vigil-fork--harness point))
         (way (car ways))
         (default-directory (file-name-as-directory directory))
         (buffer (generate-new-buffer " *vigil-fork*"))
         (process-environment (cons (concat "VIGIL_SESSION=" name) process-environment)))
    ;; Nothing more is said to it than its arguments: a program that
    ;; prints and ends may wait to be told so.
    (vigil-fork--closed
     (make-process
     :name "vigil-fork" :buffer buffer :noquery t
     :connection-type 'pipe
     :command (cons (plist-get (cdr harness) :program) (plist-get way :arguments))
     :sentinel
     (lambda (process _event)
       (unless (process-live-p process)
         (let* ((text (with-current-buffer buffer (buffer-string)))
                (made (and (eq 0 (process-exit-status process))
                           (ignore-errors (funcall (plist-get way :read) text)))))
           (kill-buffer buffer)
           (when (plist-get way :delete)
             (ignore-errors (delete-file (plist-get way :delete))))
           (cond (made
                  (dolist (other (cdr ways))
                    (when (plist-get other :delete)
                      (ignore-errors (delete-file (plist-get other :delete)))))
                  (funcall done made way))
                 ((cdr ways)
                  (vigil-fork--run point directory name (cdr ways) done))
                 (t (funcall done nil (string-trim text)))))))))))

;;;; The code: a worktree at a snapshot

(defun vigil-fork--git (root &rest args)
  "What git prints for ARGS in ROOT; an error saying what was asked if it fails."
  (or (apply #'vigil-git root args)
      (error "git %s failed in %s" (string-join args " ") root)))

(defun vigil-fork--exclude (root)
  "Have git ignore `vigil-fork-worktrees' in the repository at ROOT.
In its own list of what to ignore, which is not committed."
  (when-let* ((file (vigil-git root "rev-parse" "--git-path" "info/exclude"))
              (file (expand-file-name (string-trim file) root))
              (line (concat "/" vigil-fork-worktrees "/")))
    (unless (and (file-exists-p file)
                 (with-temp-buffer
                   (insert-file-contents file)
                   (re-search-forward (concat "^" (regexp-quote line) "$") nil t)))
      (make-directory (file-name-directory file) t)
      (write-region (concat line "\n") nil file 'append 'silent))))

(defun vigil-fork-worktree (root snapshot time branch)
  "Make a worktree of ROOT with the files of the commit SNAPSHOT: its directory.
On the new branch BRANCH, begun where the repository stood at TIME: what
SNAPSHOT has that was not committed then is not committed there either.
`vigil-fork-copy-files' are copied in.  An error if it cannot be made."
  (let* ((root (file-name-as-directory (expand-file-name root)))
         (directory (expand-file-name
                     (replace-regexp-in-string "/" "-" branch)
                     (expand-file-name vigil-fork-worktrees root)))
         ;; Where it stood then, by what git remembers of where it has been;
         ;; and else where it stands.
         (base (string-trim
                (or (and time
                         (vigil-git root "rev-parse" "--verify" "--quiet"
                                    (format-time-string "HEAD@{%F %T}" time)))
                    (vigil-fork--git root "rev-parse" "HEAD")))))
    (when (file-exists-p directory)
      (error "%s is there already" (abbreviate-file-name directory)))
    (vigil-fork--exclude root)
    (vigil-fork--git root "worktree" "add" "-q" "-b" branch directory base)
    ;; The files as they were, and the index as the commit has it: what
    ;; differs is changed and not committed, as it was.
    (vigil-fork--git directory "read-tree" "-u" "--reset" snapshot)
    (vigil-fork--git directory "reset" "-q")
    (dolist (name vigil-fork-copy-files)
      (let ((from (expand-file-name name root))
            (to (expand-file-name name directory)))
        (when (and (file-regular-p from) (not (file-exists-p to)))
          (make-directory (file-name-directory to) t)
          (copy-file from to))))
    directory))

;;;; Where a fork came from

(defun vigil-fork--origins ()
  "The directory forks are noted in, each by its conversation's id."
  (vigil-base-data-directory "forks"))

(defun vigil-fork--note (id point more)
  "Note that the conversation ID was forked at POINT, with MORE, a plist.
MORE's :kind is `fork' or `aside'; :how, what it carries; :name, what it
first reported as; :branch and :directory, where it works."
  (let ((directory (vigil-fork--origins)))
    (make-directory directory t)
    (with-temp-file (expand-file-name (concat id ".json") directory)
      (insert (json-serialize
               `((host . ,(plist-get point :host))
                 (turn . ,(plist-get point :turn))
                 (where . ,(symbol-name (plist-get point :where)))
                 (kind . ,(symbol-name (or (plist-get more :kind) 'fork)))
                 (how . ,(symbol-name (or (plist-get more :how) 'whole)))
                 (name . ,(or (plist-get more :name) ""))
                 (conversation . ,(or (plist-get point :conversation) ""))
                 (time . ,(float-time))
                 (branch . ,(or (plist-get more :branch) ""))
                 (directory . ,(or (plist-get more :directory) ""))))))))

(defun vigil-fork-conversation (session)
  "The id of the conversation SESSION last reported of, or nil."
  (ignore-errors
    (when-let* ((directory (vigil-survey--directory session))
                ((file-directory-p directory))
                (newest (car (last (directory-files directory t "\\.json\\'"))))
                (id (alist-get 'session_id (vigil-base-json-file newest)))
                ((stringp id)))
      id)))

(defun vigil-fork-origin (session)
  "What SESSION was forked from, if a fork made here: a plist, or nil.
:host, the session; :turn, the index of the turn, and :where, `before' its
prompt or `after' its reply; :kind, `fork' or `aside', a question asked of
one; :how, what it carries of the conversation: `whole', `summary' or
`digest'; :branch, the fork's own, if it has one."
  (ignore-errors
    (when-let* ((id (vigil-fork-conversation session))
                (file (expand-file-name (concat id ".json") (vigil-fork--origins)))
                ((file-readable-p file))
                (note (vigil-base-json-file file)))
      (list :host (alist-get 'host note)
            :turn (alist-get 'turn note)
            :where (intern (alist-get 'where note))
            :kind (intern (or (vigil-survey--string (alist-get 'kind note)) "fork"))
            :how (intern (or (vigil-survey--string (alist-get 'how note)) "whole"))
            :branch (vigil-survey--string (alist-get 'branch note))))))

(defun vigil-fork-origin-said (session &optional short)
  "What SESSION was forked from, in a few words; or nil if it was not.
With SHORT, in as few as say it: the session and the prompt."
  (when-let* ((origin (vigil-fork-origin session)))
    (if short
        (format "%s %s #%d"
                (if (eq (plist-get origin :kind) 'aside) "aside of" "fork of")
                (plist-get origin :host) (plist-get origin :turn))
      (format "%s %s, %s %d%s"
              (if (eq (plist-get origin :kind) 'aside) "asked aside of" "forked from")
              (plist-get origin :host)
              (if (eq (plist-get origin :where) 'before)
                  "before prompt" "after the reply to")
              (plist-get origin :turn)
              (pcase (plist-get origin :how)
                ('summary ", summarized")
                ('digest ", as a digest")
                (_ ""))))))

;;;; Opening an agent on one

(defun vigil-fork-command (fork)
  "The shell command that takes up FORK, a plist as a launcher is given.
Where it is to work, under the name it reports to vigil as."
  (format "cd %s && VIGIL_SESSION=%s %s"
          (shell-quote-argument (abbreviate-file-name (plist-get fork :directory)))
          (shell-quote-argument (plist-get fork :name))
          (mapconcat #'shell-quote-argument (plist-get fork :command) " ")))

(defun vigil-fork-launch (fork)
  "Say how FORK is taken up, and put the command that does in the kill ring.
Vigil starts no agent: what does adds its way to `vigil-fork-launch-function'."
  (let ((command (vigil-fork-command fork)))
    (kill-new command)
    (message "The fork is made.  To take it up: %s  (in the kill ring)" command)
    t))

;;;; Making one

(defun vigil-fork--branch (point)
  "A name for the branch of a fork made at POINT, now."
  (format "fork-p%d%s-%s" (plist-get point :turn)
          (if (eq (plist-get point :where) 'after) "r" "")
          (format-time-string "%m%d-%H%M%S")))

(defun vigil-fork--name (point suffix)
  "What a fork of POINT reports to vigil as: its session's name, and SUFFIX."
  (replace-regexp-in-string "[^A-Za-z0-9._-]" "-"
                            (concat (plist-get point :host) "." suffix)))

(defun vigil-fork--where-said (point)
  "Where POINT is, in a few words."
  (format "%s %s %d" (plist-get point :host)
          (if (eq (plist-get point :where) 'before) "before prompt" "after the reply to")
          (plist-get point :turn)))

(defun vigil-fork-start (point how root snapshot time)
  "Make a fork at POINT, as `vigil-fork-point' gives one, and have it opened.
HOW is what it carries of the conversation: `whole', `summary' or `digest'.
With SNAPSHOT, a commit vigil kept of the repository at ROOT at the point,
taken at TIME, the fork works in a worktree of its own with those files;
without, where the session works, on the files as they are.

The worktree is made at once, and an error if it cannot be.  The
conversation is forked by a run of its program that this does not wait for:
when it ends, `vigil-fork-launch-function' is given the fork.  Gives the
process; nil where there is nothing to fork, the point being before the
first prompt, and the worktree alone was made."
  (let* ((harness (vigil-fork--harness point))
         (branch (vigil-fork--branch point))
         (name (vigil-fork--name point branch))
         (directory (if snapshot
                        (vigil-fork-worktree root snapshot time branch)
                      (or (plist-get point :directory) root)))
         (branch (and snapshot branch))
         (fork (list :directory directory :root root :branch branch :name name
                     :agent (car harness) :host (plist-get point :host)))
         (note (concat
                (format vigil-fork-note
                        (if snapshot
                            (format " The files are as they were at this point, in a \
git worktree of their own on the branch %s: %s." branch directory)
                          " The files are as they are now, with whatever was done to \
them since."))
                " Reply with the one word: Forked.")))
    (if (vigil-fork-empty-p point)
        (progn
          (message "Nothing was said before that prompt: the fork is the code alone, in %s"
                   (abbreviate-file-name directory))
          nil)
      (message "Forking %s..." (vigil-fork--where-said point))
      (vigil-fork--run
       point directory name
       (funcall (plist-get (cdr harness) :ways) point how note nil)
       (lambda (made way)
         (if (null made)
             (message "The fork was not made%s%s"
                      (if snapshot
                          (format " (its worktree is at %s)" (abbreviate-file-name directory))
                        "")
                      (if (string-empty-p way) "" (concat ": " (vigil-ui-cut way 300))))
           (let ((fork (append (list :id (car made)
                                     :how (plist-get way :how)
                                     :command (funcall (plist-get (cdr harness) :resume)
                                                       (car made)))
                               fork)))
             (vigil-fork--note (car made) point (append '(:kind fork) fork))
             (unless (eq (plist-get way :how) how)
               (message "The fork carries a %s of the conversation: it could not be made to carry the %s"
                        (plist-get way :how) how))
             (funcall vigil-fork-launch-function fork))))))))

;;;; One question, of a fork

(defvar-local vigil-fork--asked nil "What this buffer shows the answer to: a plist.")

(defun vigil-fork--draw-answer ()
  "Draw this buffer: the question, and its answer or that it is awaited."
  (let ((inhibit-read-only t)
        (asked vigil-fork--asked))
    (erase-buffer)
    (vigil-ui-begin)
    (setq header-line-format
          (vigil-ui-header
           (propertize "Asked aside" 'face 'vigil-ui-strong)
           (format "%s, after the reply to prompt %d"
                   (plist-get asked :host) (plist-get asked :turn))
           (and (eq (plist-get asked :how) 'digest)
                (propertize "of a digest of it" 'face 'vigil-ui-dim))))
    (insert (propertize "Question\n" 'face 'vigil-ui-dim))
    (vigil-ui-block (plist-get asked :question) 2 'vigil-ui-prompt)
    (insert (propertize (cond ((plist-get asked :answer) "Answer\n")
                              ((plist-get asked :failed) "No answer\n")
                              (t "Asking...\n"))
                        'face 'vigil-ui-dim))
    (cond ((plist-get asked :answer)
           (vigil-ui-block (vigil-ui-markdown (plist-get asked :answer)) 2 'vigil-ui-dim)
           (insert "\n"
                   (propertize
                    (format "The session it was asked of knows nothing of this.  The fork that answered can be taken up: %s\n"
                            (plist-get asked :command))
                    'face 'vigil-ui-dim)))
          ((plist-get asked :failed)
           (vigil-ui-block (plist-get asked :failed) 2 'vigil-ui-bad)))
    (goto-char (point-min))))

(define-derived-mode vigil-fork-answer-mode special-mode "Vigil answer"
  "The answer to a question asked aside, of a fork of a session."
  (vigil-ui-fit #'vigil-fork--draw-answer))

(defun vigil-fork-ask (point root question)
  "Ask QUESTION of a fork made at POINT, and show the answer when it comes.
The fork knows the conversation up to POINT and works at ROOT; the session
it is forked from is left as it was, and knows nothing of the question.
Gives the buffer."
  (when (vigil-fork-empty-p point)
    (user-error "Nothing was said before that point to ask anything of"))
  (let* ((harness (vigil-fork--harness point))
         (name (vigil-fork--name point (format "aside-p%d-%s" (plist-get point :turn)
                                               (format-time-string "%m%d-%H%M%S"))))
         (buffer (generate-new-buffer
                  (format "*vigil answer: %s #%d*" (plist-get point :host)
                          (plist-get point :turn)))))
    (with-current-buffer buffer
      (vigil-fork-answer-mode)
      (setq vigil-fork--asked (list :host (plist-get point :host)
                                    :turn (plist-get point :turn)
                                    :question question))
      (vigil-fork--draw-answer))
    (vigil-fork--run
     point root name
     (funcall (plist-get (cdr harness) :ways) point 'whole question t)
     (lambda (made way)
       (when made
         (vigil-fork--note (car made) point
                           (list :kind 'aside :how (plist-get way :how) :name name
                                 :directory root)))
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (setq vigil-fork--asked
                 (append (if made
                             (list :answer (cdr made) :how (plist-get way :how)
                                   :command
                                   (vigil-fork-command
                                    (list :directory root :name name
                                          :command (funcall (plist-get (cdr harness) :resume)
                                                            (car made)))))
                           (list :failed (if (string-empty-p way)
                                             "The program printed nothing."
                                           way)))
                         vigil-fork--asked))
           (vigil-fork--draw-answer)))))
    (display-buffer buffer)
    buffer))

(provide 'vigil-fork)
;;; vigil-fork.el ends here
