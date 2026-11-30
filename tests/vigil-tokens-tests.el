;;; vigil-tokens-tests.el --- What a context is made of -*- lexical-binding: t; -*-

;; A conversation's file written the way Claude Code writes one, in a
;; directory of the test's own: the numbers are made up so that every share
;; can be worked out by hand.
;;
;;   emacs -Q --batch -L emacs -l tests/vigil-tokens-tests.el \
;;         -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'vigil-tokens)

(defun vigil-tokens-tests--said (prompt content &rest more)
  "A line of the user's side under PROMPT, saying CONTENT; and MORE of it."
  `((type . "user") (promptId . ,prompt) (timestamp . "2026-11-29T10:00:00.000Z")
    (message . ((role . "user") (content . ,content)))
    ,@more))

(defun vigil-tokens-tests--model (id context written thought &rest blocks)
  "A line of the model's message ID, with BLOCKS.
Its request read CONTEXT tokens, and it wrote WRITTEN, THOUGHT of them thought."
  `((type . "assistant") (timestamp . "2026-11-29T10:00:05.000Z")
    (message . ((id . ,id) (role . "assistant")
                (content . ,(vconcat blocks))
                (usage . ((input_tokens . 0)
                          (cache_creation_input_tokens . 1000)
                          (cache_read_input_tokens . ,(- context 1000))
                          (output_tokens . ,written)
                          (output_tokens_details . ((thinking_tokens . ,thought)))))))))

(defun vigil-tokens-tests--call (id name input)
  "The block of the call ID to the tool NAME with INPUT."
  `((type . "tool_use") (id . ,id) (name . ,name) (input . ,input)))

(defun vigil-tokens-tests--gave (id text)
  "The block of what the call ID gave back: TEXT."
  `((type . "tool_result") (tool_use_id . ,id) (content . ,text)))

(defun vigil-tokens-tests--append (file &rest entries)
  "Write ENTRIES at the end of FILE, a line each."
  (write-region (mapconcat (lambda (entry) (concat (json-serialize entry) "\n")) entries "")
                nil file t 'silent))

(defconst vigil-tokens-tests--before
  (list
   (vigil-tokens-tests--said "p1" "Fix it")
   ;; 10000 read: 2 of them the prompt, at three characters a token, and
   ;; the rest what every request begins with.
   (vigil-tokens-tests--model "m1" 10000 300 100
                              '((type . "thinking") (thinking . ""))
                              (vigil-tokens-tests--call "t1" "Bash" '((command . "make test"))))
   (vigil-tokens-tests--said "p1" (vector (vigil-tokens-tests--gave "t1" (make-string 700 ?x))))
   ;; Grew by 600: the 300 written, and so 300 for what the command printed.
   (vigil-tokens-tests--model "m2" 10600 50 0 '((type . "text") (text . "Done.")))
   (vigil-tokens-tests--said "p2" "Read the paper, and the notes")
   ;; Grew by 100: the 50 written, and so 50 for the prompt.
   (vigil-tokens-tests--model "m3" 10700 80 0
                              (vigil-tokens-tests--call "t2" "Read" '((file_path . "/a/paper.PDF"))))
   ;; The same message, in a line of its own: no other request.
   (vigil-tokens-tests--model "m3" 10700 80 0
                              (vigil-tokens-tests--call
                               "t3" "Bash" '((command . "cat notes.md src/a.el 2>/dev/null | head"))))
   (vigil-tokens-tests--said "p2" (vector (vigil-tokens-tests--gave "t2" (make-string 400 ?p))
                                          (vigil-tokens-tests--gave "t3" (make-string 600 ?q))))
   ;; Grew by 1080: the 80 written, and 1000 for what the two gave back.
   (vigil-tokens-tests--model "m4" 11780 40 0 '((type . "text") (text . "Read."))))
  "A conversation of two prompts: a command, a paper read, a file looked at.")

(defmacro vigil-tokens-tests--with-file (&rest body)
  "Run BODY with `file' naming a conversation's file that is not there yet."
  (declare (indent 0))
  `(let* ((directory (make-temp-file "vigil-tokens" t))
          (file (expand-file-name "s.jsonl" directory)))
     (clrhash vigil-tokens--ledgers)
     (unwind-protect (progn ,@body)
       (clrhash vigil-tokens--ledgers)
       (delete-directory directory t))))

(defun vigil-tokens-tests--sectors (items)
  "How many tokens of each sector ITEMS are, to the nearest one."
  (mapcar (lambda (pair) (cons (car pair) (round (cdr pair))))
          (vigil-tokens-by-sector items)))

(ert-deftest vigil-tokens-shares-what-a-context-grew-by ()
  "Each request's context is the file's count; what the model wrote is counted
too; and what came in between is what is left, shared out by its length."
  (vigil-tokens-tests--with-file
    (apply #'vigil-tokens-tests--append file vigil-tokens-tests--before)
    (let* ((ledger (vigil-tokens-ledger file))
           (items (vigil-tokens-items ledger)))
      ;; All of it is what the last request read, and what it wrote since.
      (should (= (round (vigil-tokens-now ledger)) (+ 11780 40)))
      ;; A command that only looked is a read; a paper is from outside.
      (should (equal (vigil-tokens-tests--sectors items)
                     '((system . 9998) (prompt . 52) (reply . 90) (thinking . 100)
                       (read . 650) (command . 500) (outside . 430))))
      ;; A call is one thing: what it was given and what it gave back.
      (let ((call (gethash "t1" (vigil-tokens-ledger-calls ledger))))
        (should (= (round (vigil-tokens-size call)) 500))
        (should (equal (vigil-tokens-item-what call) "Bash  make test"))
        (should (equal (vigil-tokens-item-prompt call) "p1"))
        ;; A command that ran something names no file it read.
        (should-not (vigil-tokens-item-files call)))
      ;; A tool's file, whole; and of a command that only looked, its words
      ;; that could name files.
      (should (equal (vigil-tokens-item-files (gethash "t2" (vigil-tokens-ledger-calls ledger)))
                     '("/a/paper.PDF")))
      (should (equal (vigil-tokens-item-files (gethash "t3" (vigil-tokens-ledger-calls ledger)))
                     '("notes.md" "src/a.el")))
      ;; The context a call was made in is its request's.
      (should (= (vigil-tokens-context-at file "t1") 10000))
      (should (= (vigil-tokens-context-at file "t3") 10700))
      (should-not (vigil-tokens-context-at file "t9"))
      ;; Under each prompt, what came in, and the context it ended at.
      (pcase-let ((`((,first ,after-first . ,under-first) (,second ,after-second . ,_))
                   (vigil-tokens-by-prompt ledger)))
        (should (equal (list first after-first second after-second)
                       '("p1" 10600 "p2" 11780)))
        (should (equal (vigil-tokens-tests--sectors under-first)
                       '((prompt . 2) (reply . 50) (thinking . 100) (command . 500))))))))

(ert-deftest vigil-tokens-carries-what-each-request-read-again ()
  "A thing is read by every request made while it is in the context: what
it has come to is its size that many times, and all of them together are
what the requests read."
  (vigil-tokens-tests--with-file
    (apply #'vigil-tokens-tests--append file vigil-tokens-tests--before)
    (let* ((ledger (vigil-tokens-ledger file))
           (call (lambda (id) (gethash id (vigil-tokens-ledger-calls ledger)))))
      (should (= (vigil-tokens-ledger-requests ledger) 4))
      ;; Made by the first request: the three after it read it.
      (should (= (vigil-tokens-reads ledger (funcall call "t1")) 3))
      (should (= (round (vigil-tokens-carried ledger (funcall call "t1"))) 1500))
      ;; Made by the third: only the fourth has read it.
      (should (= (vigil-tokens-reads ledger (funcall call "t2")) 1))
      (should (= (round (vigil-tokens-carried ledger (funcall call "t2"))) 430))
      ;; What every request begins with, every request read.
      (should (= (vigil-tokens-reads ledger (vigil-tokens-ledger-system ledger)) 4))
      ;; What the last wrote, none has read yet.
      (should (= (vigil-tokens-reads ledger (car (vigil-tokens-ledger-items ledger))) 0))
      (should (= (round (vigil-tokens-carried-sum ledger (vigil-tokens-items ledger t)))
                 (+ 10000 10600 10700 11780)))
      ;; Summarized away, it is read no more: what read it is still counted.
      (vigil-tokens-tests--append
       file
       '((type . "system") (subtype . "compact_boundary")
         (timestamp . "2026-11-29T10:01:00.000Z"))
       (vigil-tokens-tests--said "p2" "And now?")
       (vigil-tokens-tests--model "m5" 10400 10 0 '((type . "text") (text . "Yes."))))
      (vigil-tokens-ledger file)
      (should (= (vigil-tokens-ledger-requests ledger) 5))
      (should (= (vigil-tokens-reads ledger (funcall call "t1")) 3))
      (should (= (vigil-tokens-reads ledger (vigil-tokens-ledger-system ledger)) 5)))))

(defun vigil-tokens-tests--billed (id time model read fresh kept hour wrote &rest more)
  "A line of the model's message ID at TIME, of MODEL, billed as said.
READ from the cache, FRESH, KEPT five minutes and for an HOUR, and WROTE."
  `((type . "assistant") (timestamp . ,time)
    (message . ((id . ,id) (role . "assistant") (model . ,model)
                (content . [((type . "text") (text . "ok"))])
                (usage . ((input_tokens . ,fresh)
                          (cache_creation_input_tokens . ,(+ kept hour))
                          (cache_read_input_tokens . ,read)
                          (output_tokens . ,wrote)
                          (cache_creation . ((ephemeral_5m_input_tokens . ,kept)
                                             (ephemeral_1h_input_tokens . ,hour)))
                          ,@more))))))

(ert-deftest vigil-tokens-says-what-requests-were-billed-and-cost ()
  "Each request is billed in four parts, each at its own price; and one that
wrote most of its context to the cache, where it should have read it,
rebuilt the cache: after too long, after a summary, or for no reason seen."
  (vigil-tokens-tests--with-file
    (vigil-tokens-tests--append
     file
     (vigil-tokens-tests--said "p1" "Go")
     ;; The first: all of it is written, and that is no rebuilding.
     (vigil-tokens-tests--billed "m1" "2026-11-29T10:00:00.000Z" "claude-opus-5-5"
                                 0 1000 0 99000 500)
     ;; The same message again, with all of what it wrote.
     (vigil-tokens-tests--billed "m1" "2026-11-29T10:00:01.000Z" "claude-opus-5-5"
                                 0 1000 0 99000 2000)
     (vigil-tokens-tests--said "p1" "More")
     ;; Read from the cache, as it should be.
     (vigil-tokens-tests--billed "m2" "2026-11-29T10:01:00.000Z" "claude-opus-5-5"
                                 100000 10 2000 0 1000)
     (vigil-tokens-tests--said "p2" "After lunch")
     ;; Two hours on: past the hour it was kept, and all written again.
     (vigil-tokens-tests--billed "m3" "2026-11-29T12:01:00.000Z" "claude-opus-5-5"
                                 0 10 0 104000 1000)
     ;; A minute on, and again: nothing here says why.
     (vigil-tokens-tests--billed "m4" "2026-11-29T12:02:00.000Z" "claude-opus-5-5"
                                 20000 10 0 86000 1000 '(speed . "fast"))
     ;; Of a model nobody has priced.
     (vigil-tokens-tests--billed "m5" "2026-11-29T12:03:00.000Z" "some-other-model"
                                 106000 10 1000 0 1000))
    (let* ((ledger (vigil-tokens-ledger file))
           (requests (vigil-tokens-requests ledger)))
      (should (= (length requests) 5))
      (pcase-let ((`(,first ,second . ,_) requests))
        (should (equal (plist-get first :model) "claude-opus-5-5"))
        (should (equal (plist-get first :prompt) "p1"))
        (should (= (plist-get first :wrote) 2000))
        (should (= (vigil-tokens-request-context first) 100000))
        (should (= (vigil-tokens-request-context second) 102010))
        ;; At $4 a million read afresh, $20 written, $0.20 read from the
        ;; cache, and twice $4 written to be kept an hour.
        (pcase-let ((`(,read ,fresh ,kept ,wrote) (vigil-tokens-cost-parts first)))
          (should (= read 0.0))
          (should (< (abs (- fresh 0.004)) 1e-9))
          (should (< (abs (- kept 0.792)) 1e-9))
          (should (< (abs (- wrote 0.04)) 1e-9)))
        (pcase-let ((`(,read ,fresh ,kept ,wrote) (vigil-tokens-cost-parts second)))
          (should (< (abs (- read 0.02)) 1e-9))
          (should (< (abs (- fresh 0.00004)) 1e-9))
          ;; Kept five minutes: a quarter more than read afresh.
          (should (< (abs (- kept 0.01)) 1e-9))
          (should (< (abs (- wrote 0.02)) 1e-9))))
      ;; All of them: the one with no price is left out.
      (should (< (abs (- (car (vigil-tokens-cost requests))
                         (+ 0.836 0.05004 (+ 0.00004 0.832 0.02) (+ 0.004 0.00004 0.688 0.02))))
                 1e-9))
      (should-not (vigil-tokens-cost (last requests)))
      (should-not (vigil-tokens-price "some-other-model"))
      (should (equal (vigil-tokens-price "claude-fable-5-2") '(8.0 40.0 0.20)))
      (should (equal (vigil-tokens-price "claude-fable-5") '(10.0 50.0 1.0)))
      (should (plist-get (nth 3 requests) :fast))
      ;; How much of what was read came from the cache.
      (should (< (abs (- (vigil-tokens-cached-share (seq-take requests 2))
                         (/ 100000.0 202010)))
                 1e-9))
      ;; Where it was rebuilt, and why.
      (pcase-let ((`((,after-lunch ,why ,idle) (,again ,why-again ,_))
                   (vigil-tokens-rebuilds ledger)))
        (should (eq after-lunch (nth 2 requests)))
        (should (eq why 'idle))
        (should (= idle 7200.0))
        (should (eq again (nth 3 requests)))
        (should (eq why-again 'changed)))
      (should (= (length (vigil-tokens-rebuilds ledger)) 2))
      (should (equal (mapcar #'vigil-tokens-dollars '(0.001 0.04 3.2 128.4))
                     '("<$0.01" "$0.04" "$3.20" "$128")))))
  ;; After a summary: what is left is written anew, which is as it must be.
  (vigil-tokens-tests--with-file
    (vigil-tokens-tests--append
     file
     (vigil-tokens-tests--said "p1" "Go")
     (vigil-tokens-tests--billed "m1" "2026-11-29T10:00:00.000Z" "claude-opus-5-5"
                                 0 1000 0 99000 500)
     '((type . "system") (subtype . "compact_boundary")
       (timestamp . "2026-11-29T10:00:30.000Z"))
     (vigil-tokens-tests--said "p1" "Go on")
     (vigil-tokens-tests--billed "m2" "2026-11-29T10:01:00.000Z" "claude-opus-5-5"
                                 10000 10 0 30000 500))
    (pcase-let ((`((,_ ,why ,_)) (vigil-tokens-rebuilds (vigil-tokens-ledger file))))
      (should (eq why 'summarized)))))

(ert-deftest vigil-tokens-reads-only-what-is-new ()
  "A file is read once: what is written after is added to what was read, a
line still being written is left for the next time, and a file begun again
is read from its beginning."
  (vigil-tokens-tests--with-file
    (apply #'vigil-tokens-tests--append file (seq-take vigil-tokens-tests--before 2))
    (let ((ledger (vigil-tokens-ledger file))
          (rest (mapconcat (lambda (entry) (concat (json-serialize entry) "\n"))
                           (nthcdr 2 vigil-tokens-tests--before) "")))
      (should (= (round (vigil-tokens-now ledger)) 10300))
      ;; Half a line, and a character cut in two: nothing new.
      (write-region (substring rest 0 40) nil file t 'silent)
      (should (eq (vigil-tokens-ledger file) ledger))
      (should (= (round (vigil-tokens-now ledger)) 10300))
      (write-region (substring rest 40) nil file t 'silent)
      (should (eq (vigil-tokens-ledger file) ledger))
      (should (= (round (vigil-tokens-now ledger)) 11820))
      ;; Shorter than what was read of it: another conversation's.
      (delete-file file)
      (apply #'vigil-tokens-tests--append file (seq-take vigil-tokens-tests--before 2))
      (should-not (eq (vigil-tokens-ledger file) ledger))
      (should (= (round (vigil-tokens-now (vigil-tokens-ledger file))) 10300))
      ;; One too big to read has no ledger, and neither has none.
      (let ((vigil-transcript-limit 10))
        (should-not (vigil-tokens-ledger file)))
      (should-not (vigil-tokens-ledger (expand-file-name "none.jsonl" directory)))
      (should-not (vigil-tokens-ledger nil))
      ;; Forgotten, with its subagents'; and nothing is, of no file.
      (make-directory (expand-file-name "s/subagents" directory) t)
      (let ((sub (expand-file-name "s/subagents/agent-a1.jsonl" directory)))
        (vigil-tokens-tests--append sub (car vigil-tokens-tests--before))
        (vigil-tokens-ledger sub)
        (should (= (hash-table-count vigil-tokens--ledgers) 2))
        (vigil-tokens-forget nil)
        (should (= (hash-table-count vigil-tokens--ledgers) 2))
        (vigil-tokens-forget file)
        (should (= (hash-table-count vigil-tokens--ledgers) 0))))))

(ert-deftest vigil-tokens-a-summary-takes-the-place-of-what-was-there ()
  "Where the conversation was summarized, what it held is out of the context
but for the system's, and what the summary left is a sector of its own."
  (vigil-tokens-tests--with-file
    (apply #'vigil-tokens-tests--append file vigil-tokens-tests--before)
    (vigil-tokens-tests--append
     file
     '((type . "system") (subtype . "compact_boundary")
       (timestamp . "2026-11-29T10:10:00.000Z")
       (compactMetadata . ((trigger . "auto") (preTokens . 11820))))
     (vigil-tokens-tests--said "p2" (make-string 900 ?s) '(isCompactSummary . t))
     ;; A record of the system prompt is no part of the conversation.
     `((type . "attachment") (timestamp . "2026-11-29T10:10:01.000Z")
       (attachment . ((type . "prompt_snapshot") (systemPrompt . ,(make-string 5000 ?y)))))
     `((type . "attachment") (timestamp . "2026-11-29T10:10:01.000Z")
       (attachment . ((type . "skill_listing") (names . ["a" "b"])
                      (content . ,(make-string 269 ?z)))))
     (vigil-tokens-tests--said "p3" "go on")
     ;; 10600 read: the system's 9998, the prompt's 2 and the listing's
     ;; 100, at three characters a token; the other 500 are the summary's.
     (vigil-tokens-tests--model "m5" 10600 20 0 '((type . "text") (text . "On."))))
    (let* ((ledger (vigil-tokens-ledger file))
           (items (vigil-tokens-items ledger)))
      (should (equal (vigil-tokens-tests--sectors items)
                     '((system . 9998) (summary . 500) (prompt . 2) (reply . 20)
                       (harness . 100))))
      (should (= (round (vigil-tokens-now ledger)) 10620))
      ;; What was there is kept, as out of the context.
      (should (cl-every #'vigil-tokens-item-gone
                        (seq-difference (vigil-tokens-items ledger t) items)))
      (should (equal (alist-get 'command
                                (vigil-tokens-tests--sectors (vigil-tokens-items ledger t)))
                     500))
      (pcase-let ((`(,summary) (vigil-tokens-ledger-summaries ledger)))
        (should (= (plist-get summary :before) 11820))
        (should (= (plist-get summary :after) 10600))
        (should (numberp (plist-get summary :time)))))))

(ert-deftest vigil-tokens-a-subagents-lines-are-not-its-agents ()
  "A file is one conversation's: lines of another's in it are passed over, and
a subagent's own file is read as any other."
  (vigil-tokens-tests--with-file
    (vigil-tokens-tests--append
     file
     (vigil-tokens-tests--said "p1" "Fix it")
     (append (vigil-tokens-tests--model "s1" 5000 10 0 '((type . "text") (text . "Mine.")))
             '((isSidechain . t)))
     (vigil-tokens-tests--model "m1" 10000 30 0 '((type . "text") (text . "Done."))))
    (should (= (round (vigil-tokens-now (vigil-tokens-ledger file))) 10030))
    (let ((sub (expand-file-name "agent-a1.jsonl" directory)))
      (vigil-tokens-tests--append
       sub
       (append (vigil-tokens-tests--said nil "Look into it") '((isSidechain . t)))
       (append (vigil-tokens-tests--model "s1" 5000 10 0 '((type . "text") (text . "Mine.")))
               '((isSidechain . t))))
      (should (= (round (vigil-tokens-now (vigil-tokens-ledger sub))) 5010)))))

(ert-deftest vigil-tokens-says-a-count-shortly ()
  (should (equal (mapcar #'vigil-tokens-said '(950 1400.6 55400 1234567))
                 '("950" "1k" "55k" "1.2M"))))

(provide 'vigil-tokens-tests)
;;; vigil-tokens-tests.el ends here
