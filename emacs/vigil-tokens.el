;;; vigil-tokens.el --- What a conversation's context is made of, and how it grew -*- lexical-binding: t; -*-

;; Author: Daniel Gomez
;; Keywords: tools, processes

;;; Commentary:

;; Claude Code keeps each conversation in a file, a line for each thing said
;; in it, and with each thing the model said, how many tokens the request
;; that made it read: its context, then.  This reads that file into a ledger:
;;
;;   (vigil-tokens-ledger FILE)          the ledger of the conversation in FILE
;;   (vigil-tokens-context-at FILE ID)   the context the call ID was made in
;;   (vigil-tokens-now LEDGER)           the context as it is now
;;   (vigil-tokens-items LEDGER)         what is in it, the oldest first
;;   (vigil-tokens-by-sector ITEMS)      how much of each sector that is
;;   (vigil-tokens-by-prompt LEDGER)     what was added under each prompt
;;   (vigil-tokens-carried LEDGER ITEM)  what ITEM has come to, read again
;;                                       by each request since it came in
;;   (vigil-tokens-requests LEDGER)      each request, and what it was billed as
;;   (vigil-tokens-cost REQUESTS)        what those come to, in dollars
;;   (vigil-tokens-rebuilds LEDGER)      where the cache was rebuilt, and why
;;
;; An item is one thing that entered the context: a prompt, a reply, what
;; the model thought, a call with what it was given and what it gave back.
;; Each is of a sector (`vigil-tokens-sectors'), and has a size in tokens.
;;
;; What is counted, and what is reckoned.  The context of each request is
;; the file's own number.  So is what the model wrote in answer, and how
;; much of that was thought.  What came in between two requests -- what
;; calls gave back, a prompt, what the harness put in -- is, in all, what
;; the context grew by less what the model wrote; that is shared out among
;; the things that came in, by how long each is.  So a sector's size is
;; reckoned, and the sizes together are the count.
;;
;; What the first request read, less the prompt it was given, is the
;; system's: the system prompt, the tools, CLAUDE.md and memory, which no
;; line of the file holds.  Where the conversation was summarized, what it
;; held before is out of the context, and what the summary left in is a
;; sector of its own.
;;
;; A file is read once.  What was read is kept by the file's name, and a
;; later question reads only what was written since; nothing of the file
;; itself is kept.  Nothing here signals: a line that cannot be read is
;; passed over, and a file that cannot be read has no ledger.
;;
;; Needs vigil-survey.el, for what kind of call a tool's is, and
;; vigil-purpose.el, for which commands only looked; and what they need.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'vigil-survey)
(require 'vigil-purpose)

(defcustom vigil-transcript-limit (* 256 1024 1024)
  "The biggest transcript read for what the context is made of, in bytes.
A bigger one is not read, and nothing is said of its context."
  :type 'integer
  :group 'vigil)

(defcustom vigil-tokens-documents "\\.\\(?:pdf\\|docx?\\|pptx?\\|xlsx?\\|epub\\)\\'"
  "Which files, by their names, are counted as from outside when read.
A paper, not the code being worked on."
  :type 'regexp
  :group 'vigil)

(defconst vigil-tokens-sectors
  '((system "System" "the system prompt, the tools, CLAUDE.md and memory")
    (summary "Summary" "what summarizing the conversation left of it")
    (prompt "Prompts" "what you said")
    (reply "Replies" "what the agent said")
    (thinking "Thinking" "what the agent thought")
    (read "Read" "files read and searched, and commands that only looked")
    (edit "Written" "edits and files written")
    (command "Commands" "every other command, and what it printed")
    (outside "From outside" "the web, other services, documents")
    (subagent "Subagents" "what subagents were asked, and what they reported")
    (harness "Harness" "reminders, skills, hooks: what Claude Code put in")
    (other "Other calls" "every other call"))
  "The sectors of a context, in the order they are listed: (SECTOR NAME WHAT).")

;;;; A ledger

(cl-defstruct (vigil-tokens-item (:constructor vigil-tokens-item--make) (:copier nil))
  "One thing that entered a conversation's context."
  sector
  (tokens 0.0 :documentation "How many tokens of the context it is, as reckoned.")
  (soon 0.0 :documentation "How many more no request has read yet: a guess.")
  (time nil :documentation "When, in seconds.")
  (prompt nil :documentation "The id of the prompt it came under.")
  (id nil :documentation "For a call: its id.")
  (name nil :documentation "For a call: its tool's name.")
  (what nil :documentation "What it is, in a line.")
  (files nil :documentation
         "For a call that read or wrote files: their names, as the call has them.
A tool's one file, whole; for a command that only looked, the words of it
that could name files.")
  (gone nil :documentation "Whether it is out of the context: summarized away.")
  (first nil :documentation
         "Which request first read it, counted from 1, since it last came in.")
  (read 0 :documentation
        "How many requests read it before it was last summarized away."))

(cl-defstruct (vigil-tokens-ledger (:constructor vigil-tokens-ledger--make) (:copier nil))
  "What a conversation's file says of its context."
  (read 0 :documentation "How many bytes of the file were read.")
  (items nil :documentation "Every item, the newest first.")
  (pending nil :documentation
           "What no request has read yet, the newest first: (ITEM SIZE HOW).
HOW is `given', `written' or `thought'.")
  (calls (make-hash-table :test #'equal) :documentation "Each call's item, by its id.")
  (at (make-hash-table :test #'equal)
      :documentation "The context each call was made in, by its id.")
  (request nil :documentation "The id of the model's message being read.")
  (requests 0 :documentation "How many requests there have been.")
  (asks nil :documentation
        "Each request, the newest first: a plist.  See `vigil-tokens-requests'.")
  (context 0 :documentation "What the last request read.")
  (written 0 :documentation "What the model wrote in answer to it.")
  (thought 0 :documentation "How much of that was thought.")
  (prompt nil :documentation "The id of the prompt things are coming under.")
  (prompts nil :documentation
           "Each prompt's id and the context its last request read, the newest first.")
  (system nil :documentation "The item that is the system's.")
  (summarized nil :documentation "The summary no request has read yet, if any.")
  (summaries nil :documentation
             "Each time it was summarized, the newest first: (:time :prompt :before :after).")
  (sidechain 'unknown :documentation "Whether this is a subagent's conversation.")
  (size 0.0 :documentation "The characters of what came in, where the count is known.")
  (count 0.0 :documentation "The tokens those were."))

(defvar vigil-tokens--ledgers (make-hash-table :test #'equal)
  "The ledger of each conversation read, by its file's name.")

(defun vigil-tokens-forget (file)
  "Let go of what was read of FILE, a conversation's, and of its subagents' files.
Nothing, where FILE names none."
  (when (stringp file)
    (let ((prefix (file-name-sans-extension (expand-file-name file))) found)
      (maphash (lambda (name _) (when (string-prefix-p prefix name) (push name found)))
               vigil-tokens--ledgers)
      (dolist (name found) (remhash name vigil-tokens--ledgers)))))

;;;; How big a thing is

(defun vigil-tokens--size (value)
  "How many characters VALUE, a thing read from JSON, comes to.
A picture is counted as what one costs, whatever its size."
  (cond ((stringp value) (length value))
        ((numberp value) 4)
        ((vectorp value) (cl-loop for part across value sum (vigil-tokens--size part)))
        ((and (consp value) (equal (alist-get 'type value) "image")) 6000)
        ((and (consp value) (consp (car value)) (car (car value))
              (symbolp (car (car value))))
         (cl-loop for (key . part) in value
                  ;; What is sent whole in base64 is read as far fewer tokens.
                  sum (if (and (eq key 'data) (stringp part))
                          (/ (length part) 20)
                        (+ (length (symbol-name key)) (vigil-tokens--size part)))))
        ((consp value) (cl-loop for part in value sum (vigil-tokens--size part)))
        (t 0)))

(defun vigil-tokens--ratio (ledger)
  "How many characters of what comes in make a token, as LEDGER has found."
  (if (> (vigil-tokens-ledger-count ledger) 2000)
      (/ (vigil-tokens-ledger-size ledger) (vigil-tokens-ledger-count ledger))
    3.0))

;;;; What sector a thing is of

(defun vigil-tokens--call-sector (name input)
  "The sector a call of the tool NAME with INPUT is of.
A command that only looked is a read, as it is in a timeline."
  (pcase (vigil-survey--kind name)
    ('command (if (ignore-errors
                    (vigil-purpose-looks-p (and (consp input) (alist-get 'command input))))
                  'read
                'command))
    ('edit 'edit)
    ('read (let ((file (and (consp input) (alist-get 'file_path input))))
             (if (and (stringp file)
                      (let ((case-fold-search t))
                        (string-match-p vigil-tokens-documents file)))
                 'outside
               'read)))
    ('web 'outside)
    ('subagent 'subagent)
    (_ (cond ((not (stringp name)) 'other)
             ((string-prefix-p "mcp__" name) 'outside)
             ((member name '("Skill" "ToolSearch")) 'harness)
             (t 'other)))))

(defun vigil-tokens--call-files (name input)
  "The files a call of the tool NAME with INPUT read or wrote, as it names them.
A command's, only where it only looked: what else it names it may not have
read."
  (when (consp input)
    (if-let* ((file (vigil-survey--string (or (alist-get 'file_path input)
                                              (alist-get 'notebook_path input)))))
        (list file)
      (when-let* (((eq (vigil-survey--kind name) 'command))
                  (command (vigil-survey--string (alist-get 'command input)))
                  ((ignore-errors (vigil-purpose-looks-p command))))
        (delete-dups
         (cl-loop for (word _ how) in (car (ignore-errors (vigil-purpose--words command)))
                  when (and (eq how 'argument)
                            (not (member word '("." "..")))
                            (not (string-prefix-p "/dev/" word)))
                  collect word))))))

(defun vigil-tokens--said-sector (text meta)
  "The sector of TEXT, said on the user's side; META, if nobody typed it."
  (cond ((vigil-base-handed-back text) 'subagent)
        ((string-match-p "\\`[ \t\n]*<task-notification>" text) 'subagent)
        (meta 'harness)
        ((string-match-p "\\`[ \t\n]*<\\(?:system-reminder\\|command-\\|local-command-\\)" text)
         'harness)
        (t 'prompt)))

;;;; Reading a line

(defun vigil-tokens--add (ledger how size &rest slots)
  "Add to LEDGER an item with SLOTS, of SIZE characters, come in HOW; and give it."
  (let ((item (apply #'vigil-tokens-item--make
                     :prompt (vigil-tokens-ledger-prompt ledger) slots)))
    (push item (vigil-tokens-ledger-items ledger))
    (push (list item size how) (vigil-tokens-ledger-pending ledger))
    item))

(defun vigil-tokens--guess (ledger)
  "Say of what no request of LEDGER has read yet how much it is likely to be.
Each (ITEM HOW TOKENS), as its pending has them.  What the model wrote is
counted; what came in is reckoned by its length."
  (let* ((pending (vigil-tokens-ledger-pending ledger))
         (ratio (vigil-tokens--ratio ledger))
         (thought (float (vigil-tokens-ledger-thought ledger)))
         (written (max 0.0 (- (vigil-tokens-ledger-written ledger) thought)))
         (sum (lambda (how)
                (cl-loop for (_ size kind) in pending
                         when (eq kind how) sum (max size 1))))
         (thinking (funcall sum 'thought))
         (writing (funcall sum 'written)))
    ;; What it thought and no line holds was written all the same.
    (when (zerop thinking) (setq written (+ written thought)))
    (mapcar (pcase-lambda (`(,item ,size ,how))
              (list item how
                    (pcase how
                      ('thought (* thought (/ (float (max size 1)) thinking)))
                      ('written (* written (/ (float (max size 1)) writing)))
                      (_ (/ size ratio)))))
            pending)))

(defun vigil-tokens--keep (ledger guesses)
  "Count GUESSES, as `vigil-tokens--guess' gives them, as read: LEDGER's
items are that much bigger, and nothing of them is still to be read."
  (pcase-dolist (`(,item ,_ ,tokens) guesses)
    (cl-incf (vigil-tokens-item-tokens item) tokens)
    (setf (vigil-tokens-item-soon item) 0.0))
  (setf (vigil-tokens-ledger-pending ledger) nil
        (vigil-tokens-ledger-written ledger) 0
        (vigil-tokens-ledger-thought ledger) 0))

(defun vigil-tokens--settle (ledger context)
  "A request of LEDGER read CONTEXT tokens: share what it grew by among what came."
  (let* ((guesses (vigil-tokens--guess ledger))
         (summary (vigil-tokens-ledger-summarized ledger))
         (given (lambda (guess) (eq (cadr guess) 'given)))
         (others (lambda (guess) (and (eq (cadr guess) 'given)
                                      (not (eq (car guess) summary)))))
         (any (lambda (_) t))
         (of (lambda (which)
               (cl-loop for guess in guesses
                        when (funcall which guess) sum (nth 2 guess))))
         (scale (lambda (which to)
                  (let ((sum (funcall of which)))
                    (when (> sum 0)
                      (dolist (guess guesses)
                        (when (funcall which guess)
                          (setf (nth 2 guess)
                                (* (nth 2 guess) (/ (max to 0.0) sum)))))))))
         (was (vigil-tokens-ledger-context ledger))
         (request (cl-incf (vigil-tokens-ledger-requests ledger))))
    ;; What came since the last request, this one is the first to read.
    (dolist (guess guesses)
      (unless (vigil-tokens-item-first (car guess))
        (setf (vigil-tokens-item-first (car guess)) request)))
    (cond
     ;; The first: what nothing that came accounts for is the system's.
     ((null (vigil-tokens-ledger-system ledger))
      (when (> (funcall of any) context) (funcall scale any context))
      (let ((system (vigil-tokens-item--make
                     :sector 'system :what "What every request begins with"
                     :first request
                     :tokens (max 0.0 (- context (funcall of any)))
                     :time (vigil-tokens-item-time
                            (or (car (last (vigil-tokens-ledger-items ledger)))
                                (vigil-tokens-item--make))))))
        (setf (vigil-tokens-ledger-system ledger) system
              (vigil-tokens-ledger-items ledger)
              (append (vigil-tokens-ledger-items ledger) (list system)))))
     ;; The first since it was summarized: the system's is still there, and
     ;; what nothing else accounts for is what the summary left.
     (summary
      (let* ((system (vigil-tokens-ledger-system ledger))
             (room (progn
                     (setf (vigil-tokens-item-tokens system)
                           (min (vigil-tokens-item-tokens system) (float context)))
                     (- context (vigil-tokens-item-tokens system)))))
        (when (> (funcall of others) room) (funcall scale others room))
        ;; It came in with the request that first read it: under its prompt,
        ;; whichever was the last when it was summarized.
        (dolist (guess guesses)
          (when (funcall given guess)
            (setf (vigil-tokens-item-prompt (car guess))
                  (vigil-tokens-ledger-prompt ledger))))
        (let ((left (max 0.0 (- room (funcall of others)))))
          (if (vigil-tokens-item-p summary)
              (dolist (guess guesses)
                (when (eq (car guess) summary) (setf (nth 2 guess) left)))
            ;; No line holds the summary: what it left is there all the same.
            (push (vigil-tokens-item--make
                   :sector 'summary :tokens left :what "The conversation before, summarized"
                   :first request
                   :prompt (vigil-tokens-ledger-prompt ledger))
                  (vigil-tokens-ledger-items ledger))))
        (when-let* ((last (car (vigil-tokens-ledger-summaries ledger))))
          (plist-put last :after context))))
     (t
      (let* ((grew (- context was))
             (wrote (- (funcall of any) (funcall of given))))
        (cond
         ;; It shrank: something older was taken out, and all of it is less.
         ((< grew 0)
          (let ((kept (/ (max 0.0 (- context (funcall of any))) (max was 1.0))))
            (dolist (item (vigil-tokens-ledger-items ledger))
              (unless (vigil-tokens-item-gone item)
                (setf (vigil-tokens-item-tokens item)
                      (* kept (vigil-tokens-item-tokens item)))))))
         ;; What came in is what it grew by, less what the model wrote.
         ((and (> (funcall of given) 0) (> grew wrote))
          (cl-incf (vigil-tokens-ledger-size ledger)
                   (cl-loop for (_ size how) in (vigil-tokens-ledger-pending ledger)
                            when (eq how 'given) sum size))
          (cl-incf (vigil-tokens-ledger-count ledger) (- grew wrote))
          (funcall scale given (- grew wrote)))
         ;; It grew by less than was written: not all of it was kept.
         (t (funcall scale any grew))))))
    (vigil-tokens--keep ledger guesses)
    (setf (vigil-tokens-ledger-summarized ledger) nil
          (vigil-tokens-ledger-context ledger) context)))

(defun vigil-tokens--summarize (ledger entry time)
  "LEDGER's conversation was summarized, as ENTRY says, at TIME.
What it held is out of the context, but for the system's."
  (vigil-tokens--keep ledger (vigil-tokens--guess ledger))
  (dolist (item (vigil-tokens-ledger-items ledger))
    (unless (eq item (vigil-tokens-ledger-system ledger))
      ;; No request reads it from here on: those that did are counted.
      (when-let* ((first (vigil-tokens-item-first item)))
        (cl-incf (vigil-tokens-item-read item)
                 (1+ (- (vigil-tokens-ledger-requests ledger) first)))
        (setf (vigil-tokens-item-first item) nil))
      (setf (vigil-tokens-item-gone item) t)))
  (let ((before (alist-get 'preTokens (alist-get 'compactMetadata entry))))
    (push (list :time time :prompt (vigil-tokens-ledger-prompt ledger)
                :before (if (numberp before) before (vigil-tokens-ledger-context ledger))
                :after nil)
          (vigil-tokens-ledger-summaries ledger)))
  (setf (vigil-tokens-ledger-context ledger) 0
        ;; Until its summary is read, that it was is all that is known.
        (vigil-tokens-ledger-summarized ledger) t))

(defun vigil-tokens--take-said (ledger text time meta)
  "Add to LEDGER TEXT, said on the user's side at TIME; META, if nobody typed it."
  (let ((sector (vigil-tokens--said-sector text meta)))
    (vigil-tokens--add ledger 'given (length text)
                       :sector sector :time time
                       :what (or (vigil-survey--line text 120) ""))))

(defun vigil-tokens--take-user (ledger entry time)
  "Add to LEDGER what ENTRY, a line of the user's side written at TIME, holds."
  (let ((content (alist-get 'content (alist-get 'message entry)))
        (meta (alist-get 'isMeta entry)))
    (when-let* ((prompt (alist-get 'promptId entry))
                ((stringp prompt)))
      (unless (equal prompt (vigil-tokens-ledger-prompt ledger))
        (setf (vigil-tokens-ledger-prompt ledger) prompt)
        (push (cons prompt (vigil-tokens-ledger-context ledger))
              (vigil-tokens-ledger-prompts ledger))))
    (cond
     ((alist-get 'isCompactSummary entry)
      (setf (vigil-tokens-ledger-summarized ledger)
            (vigil-tokens--add ledger 'given (vigil-tokens--size content)
                               :sector 'summary :time time
                               :what "The conversation before, summarized")))
     ((stringp content) (vigil-tokens--take-said ledger content time meta))
     (t
      (dolist (block content)
        (pcase (and (consp block) (alist-get 'type block))
          ("tool_result"
           (let* ((id (alist-get 'tool_use_id block))
                  (item (or (gethash id (vigil-tokens-ledger-calls ledger))
                            (vigil-tokens-item--make :sector 'other :time time :id id
                                                     :what "What a call gave back"))))
             ;; A call made before it was summarized gives back after.
             (unless (memq item (vigil-tokens-ledger-items ledger))
               (push item (vigil-tokens-ledger-items ledger)))
             (setf (vigil-tokens-item-gone item) nil)
             (push (list item (vigil-tokens--size (alist-get 'content block)) 'given)
                   (vigil-tokens-ledger-pending ledger))))
          ("text"
           (when (stringp (alist-get 'text block))
             (vigil-tokens--take-said ledger (alist-get 'text block) time meta)))
          ((pred stringp)
           (vigil-tokens--add ledger 'given (vigil-tokens--size block)
                              :sector 'prompt :time time :what "A picture, or a file"))))))))

(defun vigil-tokens--take-attachment (ledger entry time)
  "Add to LEDGER what ENTRY, something Claude Code attached at TIME, holds."
  (let* ((attachment (alist-get 'attachment entry))
         (type (and (consp attachment) (alist-get 'type attachment)))
         (prompt (and (consp attachment) (alist-get 'prompt attachment))))
    (cond
     ;; A record of the system prompt: the system's, and counted there.
     ((member type '("prompt_snapshot" "credential_org")))
     ;; A prompt given while the agent worked.
     ((and (equal type "queued_command") (stringp prompt))
      (vigil-tokens--take-said ledger prompt time (alist-get 'isMeta attachment)))
     ((equal type "queued_command")
      (vigil-tokens--add ledger 'given (vigil-tokens--size prompt)
                         :sector 'prompt :time time :what "A prompt, with a picture"))
     ((stringp type)
      (vigil-tokens--add ledger 'given (vigil-tokens--size attachment)
                         :sector 'harness :time time
                         :what (string-replace "_" " " type))))))

(defun vigil-tokens--take-model (ledger entry time)
  "Add to LEDGER what ENTRY, a line of the model's written at TIME, holds."
  (let* ((message (alist-get 'message entry))
         (usage (alist-get 'usage message))
         (count (lambda (key) (let ((n (alist-get key usage))) (if (numberp n) n 0))))
         (context (+ (funcall count 'input_tokens)
                     (funcall count 'cache_creation_input_tokens)
                     (funcall count 'cache_read_input_tokens)))
         (id (alist-get 'id message)))
    ;; A message that read nothing is not the model's: an error, said as one.
    (when (> context 0)
      (unless (and (stringp id) (equal id (vigil-tokens-ledger-request ledger)))
        (let ((summarized (and (vigil-tokens-ledger-summarized ledger) t)))
          (vigil-tokens--settle ledger context)
          (push (list :time time :prompt (vigil-tokens-ledger-prompt ledger)
                      :model (alist-get 'model message)
                      :summarized summarized)
                (vigil-tokens-ledger-asks ledger)))
        (setf (vigil-tokens-ledger-request ledger) id)
        (when-let* ((prompt (car (vigil-tokens-ledger-prompts ledger))))
          (setcdr prompt context)))
      ;; What it was billed as: a message's lines say it again, and the
      ;; last of them all of what was written.
      (let* ((ask (car (vigil-tokens-ledger-asks ledger)))
             (made (alist-get 'cache_creation usage))
             (hour (let ((n (and (consp made)
                                 (alist-get 'ephemeral_1h_input_tokens made))))
                     (if (numberp n) n 0)))
             (put (lambda (key value)
                    (setq ask (plist-put ask key (max value (or (plist-get ask key) 0)))))))
        (when ask
          (funcall put :fresh (funcall count 'input_tokens))
          (funcall put :read (funcall count 'cache_read_input_tokens))
          (funcall put :kept-hour hour)
          (funcall put :kept (max 0 (- (funcall count 'cache_creation_input_tokens) hour)))
          (funcall put :wrote (funcall count 'output_tokens))
          (when (equal (alist-get 'speed usage) "fast") (setq ask (plist-put ask :fast t)))
          (setcar (vigil-tokens-ledger-asks ledger) ask)))
      (setf (vigil-tokens-ledger-written ledger)
            (max (vigil-tokens-ledger-written ledger) (funcall count 'output_tokens))
            (vigil-tokens-ledger-thought ledger)
            (max (vigil-tokens-ledger-thought ledger)
                 (let ((n (alist-get 'thinking_tokens
                                     (alist-get 'output_tokens_details usage))))
                   (if (numberp n) n 0))))
      (dolist (block (alist-get 'content message))
        (pcase (and (consp block) (alist-get 'type block))
          ("text"
           (let ((text (alist-get 'text block)))
             (when (stringp text)
               (vigil-tokens--add ledger 'written (length text)
                                  :sector 'reply :time time
                                  :what (or (vigil-survey--line text 120) "")))))
          ((or "thinking" "redacted_thinking")
           (vigil-tokens--add ledger 'thought
                              (vigil-tokens--size (alist-get 'thinking block))
                              :sector 'thinking :time time :what "Thinking"))
          ("tool_use"
           (let* ((name (alist-get 'name block))
                  (input (alist-get 'input block))
                  (call (alist-get 'id block))
                  (item (vigil-tokens--add
                         ledger 'written (+ 20 (vigil-tokens--size input))
                         :sector (vigil-tokens--call-sector name input)
                         :time time :id call :name name
                         :files (vigil-tokens--call-files name input)
                         :what (string-trim
                                (format "%s  %s" (or name "")
                                        (or (vigil-survey--summary input) ""))))))
             (when (stringp call)
               (puthash call item (vigil-tokens-ledger-calls ledger))
               (puthash call context (vigil-tokens-ledger-at ledger))))))))))

(defun vigil-tokens--take (ledger entry)
  "Read ENTRY, a line of a conversation's file, into LEDGER."
  (let* ((type (alist-get 'type entry))
         (stamp (alist-get 'timestamp entry))
         (time (and (stringp stamp)
                    (ignore-errors (float-time (date-to-time stamp)))))
         (side (and (alist-get 'isSidechain entry) t)))
    (when (member type '("user" "assistant" "attachment" "system"))
      ;; A file is one conversation's: a subagent's lines in its agent's
      ;; file, where there are any, are not its agent's.
      (when (eq (vigil-tokens-ledger-sidechain ledger) 'unknown)
        (setf (vigil-tokens-ledger-sidechain ledger) side))
      (when (eq side (vigil-tokens-ledger-sidechain ledger))
        (pcase type
          ("assistant" (vigil-tokens--take-model ledger entry time))
          ("user" (vigil-tokens--take-user ledger entry time))
          ("attachment" (vigil-tokens--take-attachment ledger entry time))
          ("system" (when (equal (alist-get 'subtype entry) "compact_boundary")
                      (vigil-tokens--summarize ledger entry time))))))))

;;;; Reading a file

(defun vigil-tokens--read (ledger file size)
  "Read into LEDGER what FILE, now SIZE bytes, holds past what was read of it.
Whole lines: one still being written is left for the next time."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file nil (vigil-tokens-ledger-read ledger) size)
    (goto-char (point-max))
    (if (not (search-backward "\n" nil t))
        (erase-buffer)
      (delete-region (1+ (point)) (point-max))
      (cl-incf (vigil-tokens-ledger-read ledger) (buffer-size))
      (goto-char (point-min))
      (while (not (eobp))
        (let ((end (line-end-position)))
          ;; Most of a conversation's file is not what was said in it.
          (when (save-excursion
                  (re-search-forward
                   "\"type\":\"\\(?:user\\|assistant\\|attachment\\|system\\)\"" end t))
            (ignore-errors
              (vigil-tokens--take
               ledger
               (json-parse-string
                (decode-coding-string (buffer-substring (point) end) 'utf-8)
                :object-type 'alist :array-type 'list
                :null-object nil :false-object nil)))))
        (forward-line 1))
      ;; What no request has read yet: so much, as far as can be told.
      (dolist (item (vigil-tokens-ledger-items ledger))
        (setf (vigil-tokens-item-soon item) 0.0))
      (pcase-dolist (`(,item ,_ ,tokens) (vigil-tokens--guess ledger))
        (cl-incf (vigil-tokens-item-soon item) tokens)))))

(defun vigil-tokens-ledger (file)
  "The ledger of the conversation in FILE, as far as it has been written.
Nil where FILE cannot be read, or is over `vigil-transcript-limit'."
  (when-let* (((stringp file))
              (file (expand-file-name file))
              ((file-readable-p file))
              (size (file-attribute-size (file-attributes file)))
              ((<= size vigil-transcript-limit)))
    (let ((ledger (gethash file vigil-tokens--ledgers)))
      ;; A file shorter than what was read of it is another's.
      (when (or (null ledger) (< size (vigil-tokens-ledger-read ledger)))
        (setq ledger (puthash file (vigil-tokens-ledger--make) vigil-tokens--ledgers)))
      (when (> size (vigil-tokens-ledger-read ledger))
        (ignore-errors (vigil-tokens--read ledger file size)))
      ledger)))

;;;; What is asked of it

(defun vigil-tokens-context-at (file id)
  "The tokens of context the call ID was made in, as FILE says; or nil."
  (when-let* (((stringp id))
              (ledger (vigil-tokens-ledger file)))
    (gethash id (vigil-tokens-ledger-at ledger))))

(defun vigil-tokens-size (item)
  "How many tokens ITEM is: those reckoned, and those no request has read yet."
  (+ (vigil-tokens-item-tokens item) (vigil-tokens-item-soon item)))

;; A thing is paid for more than once.  Every request reads the whole
;; context again, so what came in early is read by every request after it,
;; until it is summarized away: a file of 10k tokens read 50 requests ago
;; has been 500k tokens of reading, and the same file read just now, 10k.

(defun vigil-tokens-reads (ledger item)
  "How many of LEDGER's requests read ITEM: each one made while it was in."
  (+ (vigil-tokens-item-read item)
     (if-let* ((first (vigil-tokens-item-first item)))
         (max 0 (1+ (- (vigil-tokens-ledger-requests ledger) first)))
       0)))

(defun vigil-tokens-carried (ledger item)
  "How many tokens of reading ITEM has come to in LEDGER: its size, each time
a request read it.  Reckoned by the size it has now."
  (* (vigil-tokens-item-tokens item) (vigil-tokens-reads ledger item)))

(defun vigil-tokens-carried-sum (ledger items)
  "How many tokens of reading ITEMS have come to in LEDGER."
  (cl-loop for item in items sum (vigil-tokens-carried ledger item)))

(defun vigil-tokens-items (ledger &optional all)
  "What is in LEDGER's context now, the oldest first.
With ALL, what was summarized away as well."
  (let (found)
    (dolist (item (vigil-tokens-ledger-items ledger))
      (when (or all (not (vigil-tokens-item-gone item)))
        (push item found)))
    found))

(defun vigil-tokens-sum (items)
  "How many tokens ITEMS come to."
  (cl-loop for item in items sum (vigil-tokens-size item)))

(defun vigil-tokens-now (ledger)
  "How many tokens LEDGER's context is now: what the next request will read."
  (vigil-tokens-sum (vigil-tokens-items ledger)))

(defun vigil-tokens-by-sector (items)
  "How many tokens of each sector ITEMS are: ((SECTOR . TOKENS) ...).
In the order of `vigil-tokens-sectors', the sectors with nothing left out."
  (let (sums)
    (dolist (item items)
      (cl-incf (alist-get (vigil-tokens-item-sector item) sums 0.0)
               (vigil-tokens-size item)))
    (cl-loop for (sector . _) in vigil-tokens-sectors
             for sum = (alist-get sector sums)
             when (and sum (>= sum 0.5)) collect (cons sector sum))))

(defun vigil-tokens-by-prompt (ledger)
  "What came into LEDGER's context under each prompt, the oldest first.
Each (PROMPT CONTEXT . ITEMS): the prompt's id, the context its last request
read, and what came under it, the oldest first, what has since been
summarized away as well.  What came before any prompt is under nil."
  (let ((groups (make-hash-table :test #'equal)))
    (dolist (item (vigil-tokens-ledger-items ledger))
      (unless (eq item (vigil-tokens-ledger-system ledger))
        (push item (gethash (vigil-tokens-item-prompt item) groups))))
    (append
     (when-let* ((before (gethash nil groups)))
       (list (cons nil (cons nil before))))
     (mapcar (pcase-lambda (`(,prompt . ,context))
               (cons prompt (cons context (gethash prompt groups))))
             (reverse (vigil-tokens-ledger-prompts ledger))))))

;;;; What it was billed as, and what that comes to

;; A request is billed in four parts.  What it reads from the cache is the
;; cheapest; what it reads that was not there, the plain price; what it
;; writes to the cache to be read from next time, more than that; and what
;; the model writes, the most.  A conversation that goes well reads nearly
;; everything from the cache.  One left alone past the cache's lifetime, or
;; summarized, reads it all afresh and writes it all again, once: that
;; request is where the cache was rebuilt, and is what an idle hour costs.

(defcustom vigil-tokens-prices
  '(("fable-5-2\\|mythos-5-2" 8.0 40.0 0.20)
    ("fable-5-1\\|mythos-5-1" 10.0 50.0 0.25)
    ("fable-5\\|mythos-5" 10.0 50.0 1.0)
    ("opus-5-5" 4.0 20.0 0.20)
    ("opus-5\\|opus-4-[5-8]" 5.0 25.0 0.50)
    ("sonnet-5-5" 2.0 10.0 0.10)
    ("sonnet-5" 2.0 10.0 0.20)
    ("sonnet-4" 3.0 15.0 0.30)
    ("haiku-5-5" 0.10 0.50 0.01)
    ("haiku-4-5" 1.0 5.0 0.10))
  "What models cost, in dollars for a million tokens: (REGEXP INPUT OUTPUT READ).
The first whose REGEXP matches a model's name is its price: INPUT for what
a request reads that is not cached, OUTPUT for what the model writes, and
READ for what is read from the cache.  What is written to the cache costs
`vigil-tokens-cache-premium' times INPUT.

These are Anthropic's list prices for its own API as of November 2026.
They change, other platforms have their own, a request in fast mode costs
more, and a subscription is not billed by the token at all: what is said
from them is what the tokens would cost at these prices."
  :type '(repeat (list regexp number number number))
  :group 'vigil)

(defcustom vigil-tokens-cache-premium '(1.25 . 2.0)
  "What writing to the cache costs, as a multiple of the price of reading afresh.
\(FIVE-MINUTES . HOUR): for what is kept five minutes, and what is kept an hour."
  :type '(cons number number)
  :group 'vigil)

(defcustom vigil-tokens-rebuilt 0.5
  "How much of its context a request wrote to the cache for it to have rebuilt it.
A share, of a context no smaller than `vigil-tokens-rebuilt-least'."
  :type 'number
  :group 'vigil)

(defcustom vigil-tokens-rebuilt-least 20000
  "The smallest context whose cache being rebuilt is worth saying."
  :type 'natnum
  :group 'vigil)

(defun vigil-tokens-requests (ledger)
  "LEDGER's requests, the oldest first: each a plist.
:time, when; :prompt, the id of the prompt it was made under; :model; and
how many tokens it :read from the cache, read :fresh, wrote to the cache to
be :kept five minutes and to be :kept-hour, and :wrote in answer.
:summarized, if it is the first since the conversation was summarized, and
:fast, if it was made in fast mode."
  (reverse (vigil-tokens-ledger-asks ledger)))

(defun vigil-tokens--of (request key)
  "How many tokens of the kind KEY REQUEST was billed."
  (or (plist-get request key) 0))

(defun vigil-tokens-request-context (request)
  "How many tokens REQUEST read in all: its context."
  (+ (vigil-tokens--of request :read) (vigil-tokens--of request :fresh)
     (vigil-tokens--of request :kept) (vigil-tokens--of request :kept-hour)))

(defun vigil-tokens-price (model)
  "The price of MODEL, a model's name: (INPUT OUTPUT READ); nil if none is known."
  (and (stringp model)
       (cdr (cl-find-if (lambda (price) (string-match-p (car price) model))
                        vigil-tokens-prices))))

(defun vigil-tokens-cost-parts (request)
  "What REQUEST comes to, in dollars, part by part; nil with no price for its model.
\(READ FRESH KEPT WROTE): what it read from the cache, what it read afresh,
what it wrote to the cache, and what the model wrote."
  (pcase-let ((`(,input ,output ,read) (vigil-tokens-price (plist-get request :model))))
    (when input
      (list (* read (vigil-tokens--of request :read) 1e-6)
            (* input (vigil-tokens--of request :fresh) 1e-6)
            (* input 1e-6
               (+ (* (car vigil-tokens-cache-premium) (vigil-tokens--of request :kept))
                  (* (cdr vigil-tokens-cache-premium) (vigil-tokens--of request :kept-hour))))
            (* output (vigil-tokens--of request :wrote) 1e-6)))))

(defun vigil-tokens-cost (requests)
  "What REQUESTS come to, in dollars: (TOTAL READ FRESH KEPT WROTE).
Nil where none of them is of a model with a price; those that are not are
left out."
  (let ((sums nil))
    (dolist (request requests)
      (when-let* ((parts (vigil-tokens-cost-parts request)))
        (setq sums (if sums (cl-mapcar #'+ sums parts) parts))))
    (and sums (cons (apply #'+ sums) sums))))

(defun vigil-tokens-cached-share (requests)
  "How much of what REQUESTS read came from the cache: from 0 to 1; or nil."
  (let ((read (cl-loop for request in requests sum (vigil-tokens--of request :read)))
        (all (cl-loop for request in requests sum (vigil-tokens-request-context request))))
    (and (> all 0) (/ (float read) all))))

(defun vigil-tokens-rebuilds (ledger)
  "The requests of LEDGER that rebuilt the cache, the oldest first.
Each (REQUEST WHY IDLE): one that wrote to the cache most of a context worth
the saying, where it should have read it.  WHY is `summarized', where the
conversation had just been summarized, which writes what is left of it
anew; `idle', where it came after longer than the cache is kept, IDLE
seconds after the request before it; or `changed', where neither: something
early in what every request begins with was not what it had been.  The first
request of all is none: there was nothing to read."
  (let ((before nil) (found nil))
    (dolist (request (vigil-tokens-requests ledger))
      (let* ((context (vigil-tokens-request-context request))
             (kept (+ (vigil-tokens--of request :kept)
                      (vigil-tokens--of request :kept-hour)))
             (idle (and before (plist-get request :time) (plist-get before :time)
                        (- (plist-get request :time) (plist-get before :time)))))
        (when (and before
                   (>= context vigil-tokens-rebuilt-least)
                   (>= kept (* vigil-tokens-rebuilt context)))
          (push (list request
                      (cond ((plist-get request :summarized) 'summarized)
                            ;; Past what the one before it was kept for.
                            ((and idle
                                  (>= idle (if (> (vigil-tokens--of before :kept-hour) 0)
                                               3600
                                             300)))
                             'idle)
                            (t 'changed))
                      idle)
                found)))
      (setq before request))
    (nreverse found)))

(defun vigil-tokens-dollars (amount)
  "AMOUNT of dollars, shortly: $0.04, $3.20, $128."
  (cond ((< amount 0.005) "<$0.01")
        ((< amount 100) (format "$%.2f" amount))
        (t (format "$%d" (round amount)))))

(defun vigil-tokens-said (n)
  "N tokens, shortly: 950, 55k, 1.2M."
  (let ((n (round n)))
    (cond ((< n 1000) (format "%d" n))
          ((< n 1000000) (format "%dk" (round n 1000)))
          (t (format "%.1fM" (/ n 1e6))))))

(provide 'vigil-tokens)
;;; vigil-tokens.el ends here
