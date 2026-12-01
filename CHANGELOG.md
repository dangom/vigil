# Changelog

All notable changes to vigil are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and
vigil adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html). While it is
0.x, a new command, view or hook is a minor version, and a fix or a change to something
already there is a patch.

The version is in three places, kept the same: here, `VIGIL_VERSION` in `bin/vigil`
(`vigil version`), and `Version:` in `emacs/vigil.el`.

## [Unreleased]

### Added

- What changed after a prompt is one prompt of several, in Magit's diff or the plain
  one. `]` and `[` go to the next prompt of the session and the one before, passing
  over those after which nothing changed; `/` narrows the files to code, tests or
  documentation, to what the prompt is known to have written, or to the rest; `=` orders
  them by name, by kind, or the most changed first; `.` goes to the prompt in its
  session's buffer; `,` lists the prompts; `;` on a hunk in Magit shows the call that
  wrote it. `d` on a prompt opens it this way everywhere: in a session's buffer, in
  `vigil-review`, and wherever a prompt is listed. `vigil-snapshot-step-mode`,
  `vigil-snapshot-order`, `vigil-magit-inspect-call`.
- `M-x vigil-snapshot-log`, `B` in a session's buffer: the prompts given in a
  repository, the newest first, each with how many files and lines changed after it, as
  a log of commits is. `RET` shows a prompt's changes, `/` lists one session's, and a
  column's heading sorts by it. `vigil-snapshot-log-most`.
- `M-x vigil-team`, `U` in a session's buffer and `t` in the list of every agent: a
  session's agents at work together. Under each prompt that launched subagents, the
  session's own agent and each subagent on a line: how it stands, for how long, how many
  calls, when it worked and at what, on one line of time for all of them, what it was
  asked, and what it is doing now or reported. The agent at point is beside the list:
  the calls it has going, its last calls, what it wrote and what it reported.
  `vigil-team.el`, `vigil-team-refresh`, `vigil-team-lane-width`, `vigil-team-calls`,
  `vigil-team-asked-lines`, `vigil-team-detail`.
- `M-x vigil-agents` shows the work across every session. Each session is drawn on one
  line of time, the last hour up to now, and `z` makes that 15 minutes, 6 hours or a
  day. Under a session are its subagents that worked in that time, a line each on the
  same line of time. The agent at point is under the list, and `RET` on a subagent
  opens that subagent alone. `vigil-agents-span`, `vigil-agents-spans`,
  `vigil-agents-lane-width`, `vigil-agents-detail`.
- `M-x vigil` shows one subagent alone. `i` on a subagent, or `RET` on one in
  `M-x vigil-team`, opens the session's buffer of that agent: what it was asked is its
  prompt, its calls are its calls, what it reported is its reply, and every view is of
  it, the context and what it cost from its own conversation. `^` goes back up.
- `M-x vigil` has a view of what was done again, `e`: the commands run more than once
  with how many runs failed, the files read more than once with what the reads after
  the first came to, and the files written more than once with how many of the lines
  written stand; each with the prompts it happened under.
- The context view says what the requests cost, part by part, at the prices of
  `vigil-tokens-prices`; how much of what they read came from the cache; what each
  prompt's requests came to; and each request that rebuilt the cache, with what that
  cost and why. `vigil-tokens-requests`, `vigil-tokens-cost`, `vigil-tokens-rebuilds`.
- `M-x vigil-running` counts under a command the processes it started and let go of,
  and says what they are doing.
- A kept file says which call last wrote it before the command that named it.
- The hook keeps the files a command names outside the directory it runs in -- a script
  in `/tmp`, the file its output is sent to -- as they are when the command begins and
  when it ends, by what is in them (`VIGIL_FILES_MAX`, `VIGIL_FILES_MOST`,
  `VIGIL_FILES_DAYS`). A command inspected shows them under Files: the file as the
  command found it, what the command changed in it, what it wrote, and, while it runs,
  the end of a file as it is now. `vigil-kept.el`, `vigil-kept-lines`,
  `vigil-kept-now-lines`.
- vigil works without cooked. Every file loads in an Emacs that has nothing of it, and
  a session whose agent runs in any other terminal, started with `VIGIL_SESSION` set, is
  shown by `M-x vigil` as any is. A call opens from a list where the agent is in no
  buffer: the session's reports are read into a buffer of their own
  (`vigil-agent-buffer`), and the call is shown in a window where there is no pop-up
  frame. `X`, the context entry by entry, works the same way.
- `vigil-session`: a buffer that names a session is its agent's, as one attached to a
  hosted session of cooked's is. For another terminal inside Emacs.
- In the agent's conversation, the mark of a call is coloured for what the call was: a
  read (a command that only looked among them), an edit (a command that wrote a file), a
  command, a subagent, what came from outside, or another call; and a gauge in the right
  fringe of its line says how full the context was when it was made, of
  `vigil-context-window`. `vigil-mark-kinds`, `vigil-mark-context`, and the faces
  `vigil-mark-read` and the rest.
- `vigil-show.el`: how vigil shows a buffer over what is there. cooked's pop-up where it
  can be loaded, a window where it cannot.

### Fixed

- A conversation resumed has its reports again. They are kept by the session's name, one
  conversation at a time, and starting an agent clears what the last one left: resuming
  from inside a new agent is a start and then a resumption, which left the conversation
  with nothing before that moment. They are put back from the archive, where the archive
  is on; `vigil restore SESSION [ID]` does it by hand.
- And they are shown. What the new agent reported under the name goes when the
  conversation is resumed, as an earlier agent's does at a start: its start, later than
  everything put back, had `M-x vigil` begin the conversation there. Reports put back are
  read in the order they happened, with the ones read before them, not after.
- What changed after a prompt is no longer cut short where a message was sent while its
  agent worked, or a subagent handed back: each has a snapshot under the prompt's own
  id, which was taken for the next prompt. Such a prompt is listed once by
  `M-x vigil-snapshot-changes-after`, where it was listed once for each.

### Changed

- `d` on a prompt in a session's buffer says beside each file what the archive knows to
  have changed it, as it does wherever a prompt is listed; and where nothing changed
  after the prompt it says so, and opens no empty diff.
- The plain buffer a prompt's changes are shown in without Magit is selected, as
  Magit's is.
- `M-x vigil-agents` is laid out to all of its window's width and no line wraps. How a
  session stands is its mark alone, which the header names; the prompt it is on and how
  many subagents it has are no longer columns; its repository is one only where its name
  does not say it; and how long ago is said as `5d ago`.
- The lines an agent wrote are no longer marked in the fringe of your files unless
  `vigil-mark-edits` is set. `M-x vigil-blame` says who wrote a line either way.
- From `M-x vigil`, opening a call or the context of a session that is not open in this
  Emacs shows it, where it said the session was not open.

## [0.11.0] - 2026-11-29

### Added

- `M-x vigil` has a view of the agent's context, `x`: how big it is now and of what
  sectors, as a bar and a line each (the system's, your prompts, replies, thinking, what
  was read, written, run, what came from outside, subagents, what the harness put in,
  and what a summary left); what each prompt added to it, the last first, with where the
  conversation was summarized; and the biggest things in it. Beside the list, the prompt
  at point is what it added. The status view says how big the context is.
- A sector of the context opens into what is of it, beside the list or under its line:
  the files it read or wrote, each with how much it came to, how many times, under which
  prompts and when, whether a tool read it or a command that only looked named it; then
  each thing, the biggest first. From a line there, `RET` opens the call or the file,
  `o` visits the file, `c` goes to the call in the list of commands and `P` to its
  prompt.
- `vigil-tokens.el`: the ledger of a conversation, read from Claude Code's transcript.
  The context of each request and what the model wrote are the transcript's counts;
  what came in between is shared out by its length. `vigil-tokens-ledger`,
  `vigil-tokens-items`, `vigil-tokens-by-sector`, `vigil-tokens-by-prompt`,
  `vigil-tokens-context-at`, and the options `vigil-tokens-documents` and
  `vigil-status-context-biggest`.
- In `M-x vigil-context`, each call says how many tokens of the context it came to, and
  the top of the buffer how big the context is now and of what.
- The context view says what a thing has carried, beside how big it is: its size, once
  for every request made while it was in the context, which is what it cost to keep. A
  column in the lists of things and of files, a line at the top for all of it, and for
  the call beside the list how many requests have read it since.
  `vigil-tokens-reads`, `vigil-tokens-carried`.
- `M-x vigil` has a view of what the commands used, `m`: each program they ran, and each
  script one was given, with how many commands it was in, how long the ones it led took
  and how much of all the time that is, how long all of them took, on average and at
  most, how many failed, and where it is; the most used first, or with `D` the one that
  led for longest. The commands that used it are beside the list or under its line.
  Under them, the agent's own tools, counted the same way. `vigil-purpose-uses`.
- `vigil grammars`, and `M-x vigil-grammars-install`: build the tree-sitter grammars
  Emacs highlights Rust, TypeScript, Go, YAML, Dockerfiles, CMake and Markdown by, those
  that are missing, once, into `~/.local/share/vigil/grammars`, from the sources Emacs
  names. `vigil-grammars.el`, with the options `vigil-grammars` and
  `vigil-grammars-directory`; `vigil doctor` says how many are there.
- What a command printed is highlighted as the file it is, where the command only
  printed one file or lines of it: `cat`, `head`, `tail`, `sed -n '10,40p'`.

- The Perl in a command is laid out. A program that is nothing but substitutions, as an
  agent's edit of a file is, shows what each replaces and with what on lines of their
  own, broken where the text has a `\n`; any other is laid out by perltidy, where it is
  installed (`vigil-command-perltidy`).

### Changed

- A file that was read is highlighted by a tree-sitter mode where its grammar is there,
  by the `#!` line it begins with where its name says nothing, and as Markdown by
  `markdown-ts-mode` where no other mode is installed (`vigil-command-file-modes`).
  Highlighting never asks whether to install a grammar.
- The Perl in a command, and a Perl file a command names or writes, is highlighted by
  `cperl-mode`: inside its regular expressions too, each of which `perl-mode` showed as
  one string.
- In `M-x vigil`, `x` is the context view; `X` opens `M-x vigil-context`, the context
  entry by entry, which `x` opened before.
- `c` on a call's line in any view of `M-x vigil` lists the commands at that command.
  A view shown at a prompt is at the prompt's own line.
- The context a call was made in is read from the same ledger. The transcript is read
  once and nothing of it is kept, where a copy of it was held for as long as its agent's
  buffer; `vigil-transcript-limit` is as it was.

## [0.10.0] - 2026-11-25

### Added

- `K` in `M-x vigil` forks the session at the prompt at point, before the prompt or after
  its reply: a conversation of its own that knows what the session knew there and
  nothing after, the session left as it is. It carries the whole of the conversation, a
  summary of it made as the fork is made, or a digest of it from vigil's records, as
  chosen, having said how big the conversation is there. It works in a git worktree of
  its own with the files as vigil's snapshot has them at that point; `C-u K` forks on
  the files as they are.
- `Q` asks one question aside, of the session as it stood after the reply at point: a
  fork answers, in a buffer of its own, and the session knows nothing of it.
- `vigil-fork-harnesses`: each program whose conversations are forked, with the ways it
  has, tried in turn until one makes the fork. Claude Code: resumed up to a message and
  forked; a copy of its file up to the point, where it has been summarized since; a
  digest. pi: a digest, to a new session.
- `vigil-fork-launch-function`: what opens an agent on a fork. Vigil's own puts the
  command that does in the kill ring; what starts agents adds its way to it, and vigil
  knows nothing of what that is.
- A fork reports to vigil under a name of its own, `<session>.<branch>`, the run that
  makes it included. `M-x vigil-agents` says what each fork is a fork of, and lists once
  two sessions that are one conversation; a fork's own buffer says where it came from.
- `vigil-fork.el`: `vigil-fork-point`, `vigil-fork-digest`, `vigil-fork-worktree`,
  `vigil-fork-start`, `vigil-fork-ask`, `vigil-fork-origin`, and the options
  `vigil-fork-worktrees`, `-copy-files`, `-note`, `-digest-limit` and `-ask-tools`.

### Fixed

- Of two prompts given within five seconds, the second was given the first's snapshot,
  and so what changed after the first. Each has the one kept nearest it.

## [0.9.0] - 2026-11-25

### Added

- `M-x vigil` has a view of the session's subagents, `u`: each on a line, with the prompt
  it was launched under, how long it was at work, its kind, its calls, the files it wrote
  and what it was asked. The one at point is its own thread, beside the list or under
  its line: a timeline of its calls, what it was asked in full, each call, the files it
  wrote, and what it reported.
- `M-x vigil-agents`, and `O` in a session's buffer: every session that has reported in
  the last day on a line, those at work first. For each, how it stands (at work, quiet,
  done), its repository, the prompt it is on and for how long, the subagents it has at
  work, what changed since the prompt, the prompt, and the call going now or the first
  line of what it answered. `RET` opens the session, `l` its changes, `u` its
  subagents, `o` its agent's buffer. It reads itself again while it is on screen.
- The list of commands says which kind of subagent ran a command, under "By".
- `vigil-survey-subagents` gives what a subagent reported, whole, and the call that
  launched it; a step has the file an edit or a read was of, and what a subagent was
  asked, whole.

### Changed

- In a timeline, the call that launched a subagent is drawn for as long as the subagent
  was at work, not for the instant it took to launch one that is not waited for.

### Fixed

- What a subagent hands back was taken for a prompt of the user's: it began a turn of
  its own, split the turn it belonged to, and was listed among the prompts. The turn now
  goes on through it, in `M-x vigil`, the graph and an agent's buffer; and what changed
  after a prompt is counted to the next prompt, not to what was handed back.
- What a subagent that is not waited for reported was not kept: it is read from the call
  it hands it back with.
- A file a subagent wrote while a command of its agent's ran was put down to the
  command, and a look was listed as a write. A file another call edited meanwhile is
  that call's.
- The agent's summary of a conversation grown long was listed as a subagent.
- A call that hands a report back, or asks the user a question, had no words: it says
  the report's first line, or the question.

## [0.8.0] - 2026-11-25

Nothing here changes what is shown. Load the files again, or restart Emacs: what was
one file is four.

### Changed

- `vigil-status.el` is four files, by what each is for: what is read of a session and
  every option (`vigil-status-session.el`), how it is drawn (`vigil-status-views.el`),
  the window beside (`vigil-status-detail.el`), and the buffer, its commands and keys
  (`vigil-status.el`).
- What a command is for is told in one place, `vigil-purpose.el`: that it only looked,
  or wrote by its words, is one of its tags, and the three kinds a command is counted
  and drawn as come from them. Every command has at least one.
- Folding is `vigil-ui.el`'s, for the review and the session's buffer alike.
- Every option is under one group, `vigil`, and all of `M-x vigil`'s are in one table
  in the README.
- Renamed, the old names still working: `vigil-status-strip-width` to
  `vigil-status-timeline-width`; `vigil-status-looking-programs`, `-looking-git`,
  `-writing-programs`, `-looks-p` and `-writes-p` to `vigil-purpose-`'s; and the
  commands `vigil-review-toggle` and `-toggle-all` to `vigil-ui-fold-toggle` and
  `-toggle-all`.

### Removed

- What nothing used, and what was written twice: two ways of saying what changed, two
  of showing a commit, three of going to a file's line, four commands that were one.

## [0.7.0] - 2026-11-25

### Added

- What a command was for: writing code, tests or documentation, by the files that
  differed after it; testing, checking, version control and setting up, by the programs
  it runs. Commands says it of each command and counts them, a prompt's turn is summed
  up by it, and a timeline draws a run of tests or a check apart. `vigil-purpose-rules`.
- Beside a command: why it was said to be each, the programs it runs and where they
  are, and of each Python program inside it what it imports, writes, reads and runs and
  how many assertions it makes, read off its syntax tree without running it.
- `vigil-purpose.el`, which says these of a command as text.

### Changed

- Commands says what a command was for where it said whether it ran or wrote.

## [0.6.0] - 2026-11-25

### Added

- A command shown whole in `M-x vigil` is laid out to be read, as in a call's frame:
  printed again by `shfmt` with long chains broken, highlighted as shell, and the
  programs inside it taken out to blocks of their own, formatted and highlighted in
  their language. `vigil-status-tidy` turns it off.
- What `shellcheck` says of a command is under it: warnings and errors, with where and
  their codes. `vigil-status-shellcheck` and `vigil-status-shellcheck-level`.
- In a list, a command its agent did not describe is the command itself on one line,
  highlighted.

## [0.5.3] - 2026-11-25

### Changed

- A command is a write by its words as well: a redirection to a file, `sed -i`, or a
  program that writes, moves or removes files. That finds writes outside the
  repository, and writes where no snapshot is kept.

### Fixed

- A command that sends one stream to another (`2>&1`) was never a look.

## [0.5.2] - 2026-11-25

### Changed

- A command after which the files differed is a write, counted apart and drawn in a
  timeline as an edit is: an agent writes files with commands as much as with its
  editing tools, and its timelines were all commands.
- An edit, which takes no time, is drawn in a timeline where it was made.
- Every list is the last first: Prompts, Answers, Commands and Build, as Status was.

## [0.5.1] - 2026-11-25

### Changed

- A command that only looked (`cat`, `grep`, `sed -n`, `git log`) is a look, not a
  command: by its words, and by no snapshot saying it changed files. Looks are counted
  apart, drawn as reads in a timeline, and left out of Commands, where `L` lists them.
  Commands says of each command whether it ran or wrote.
- Beside a command in Commands is now the command itself, whole.
- No line is left between one changed file and the next where their diffs are folded,
  and a file's mark is beside its name.

## [0.5.0] - 2026-11-25

### Added

- `M-x vigil` is lists, with what is at point shown in full in a window beside: a
  prompt's calls and reply, a reply alone, a command, a file's diff, a commit. It
  follows point. `v` puts what a line led to back under the line, and
  `vigil-status-detail` chooses how a buffer begins.
- A timeline beside each prompt: its turn as a strip, as long as the turn was, each
  character the kind of call that took most of that share of it. The turn at point has
  the same as wide as its window.
- `q` in a session's buffer closes the window beside it as well.

### Fixed

- A buffer shown in a window that is not the selected one was laid out in the wrong
  order: asking the window its width moved point to where the window's was.

## [0.4.1] - 2026-11-25

### Fixed

- The files and lines beside a prompt were those of its whole turn, all beside the
  turn's first prompt: a message sent while the agent worked is kept under the same id,
  and was taken for the same prompt. Each prompt now has what changed between its own
  snapshot and the next prompt's, and `d` on it shows that.
- Loading `vigil-status.el` or `vigil-review.el` again gives buffers already open the
  keys that are new: `l` was undefined after updating without restarting Emacs.

### Changed

- A prompt and a reply are each a block with a rule down its left side, filled to
  `vigil-ui-text-width` (88 columns) however wide the window.
- Status lists its last prompts and the commits the last first.

## [0.4.0] - 2026-11-25

### Added

- A Changes view in `M-x vigil` (`l`), and `M-x vigil-live`: the files changing now,
  the last written first, and the diff of each. It follows the last change as it is
  made (`F`), counts from the last prompt or from the session's beginning (`T`), and
  `RET` on a line of a diff visits its file there.
- `M-x vigil` reads the session again by itself as its agent reports, leaving the
  buffer where it was: the same line, the same things folded.
- `C-c C-s` in an agent's buffer opens `M-x vigil`, and `C-c C-w` what is changing now.
- Status lists the files changing now, and the repository's branch is in the header.
- `vigil-ui.el`: how vigil's buffers are laid out, and the faces they use, each
  inheriting a standard one.

### Changed

- `M-x vigil` and `M-x vigil-review` are laid out anew. The views are tabs in the tab
  line and the session is in the header line. What was a run of sentences is a sheet
  of labels; what was a list is a table, its columns aligned, fitted to the window and
  laid out again when the window's width changes. Prompts and replies wrap at words
  and hang under where they begin, and are copied as they were written. Replies show
  Markdown's headings, bold, code and bullets. A mark at the beginning of a line says
  whether it is folded.
- `vigil snapshot --now` keeps no new snapshot when nothing has changed since the last:
  it gives that one.

## [0.3.1] - 2026-11-25

Run `vigil setup` again after updating, and restart the agents: the hook has one more
event to listen for. `vigil doctor` says "partly" until then.

### Fixed

- A call that failed is said to have failed, and when. Claude Code reports one as an
  event of its own (`PostToolUseFailure`), which vigil did not listen for: a command
  that failed was shown as still running, in the session's views, the graph, the turn's
  list and the archive.

## [0.3.0] - 2026-11-25

### Added

- `M-x vigil`: one buffer for a session, and a key to each way of looking at it.
  - Status: the session in short, what it built, its last prompts, and the commits
    since it began.
  - Prompts: each prompt with what it led to, call by call, and its reply.
  - Answers: the replies alone, to read and to copy (`w`).
  - Commands: every command the session ran, when, and for how long; `D` lists the
    longest first.
  - Build: the prompts and the repository's commits in order, each commit with the
    versions it added to the changelog.
  - `?` shows a menu of these and of the rest of vigil: review, context, turns, graph,
    focus, running commands, the repository's changes, the archive.
- `vigil-graph-rows`: a session's turns as graphs, one a turn.

### Changed

- `vigil-graph` draws each turn as a row of its own, one under another, every row
  beginning at the left with its prompt. A reply is no longer joined to the next
  prompt.

## [0.2.0] - 2026-11-25

### Added

- `M-x vigil-review`: what a session built, against what was there when it began, from
  the snapshots vigil keeps.
  - An overview of the session: its prompts, each with how many files changed after it,
    and a tree of the files new, changed or gone.
  - The tree steps through the session a snapshot at a time (`.` and `,`), or plays
    (`SPC`).
  - A reading buffer of the files one after another: the lines the session put in
    highlighted, the definitions it did not touch folded, and `F` to lay it over
    several windows with `follow-mode`.
- `vigil version`, and the version at the top of `vigil doctor`.
- This changelog.

## [0.1.0] - 2026-11-24

Everything before versions were kept, from 2026-11-15 on.

### Added

- `bin/vigil`, a hook that keeps what Claude Code reports, and `vigil.el`, which shows
  it in Emacs beside the agent.
- The agent's edits marked in your files, and its commands shown as compilations.
- Commands laid out to be read: Python, JavaScript, Emacs Lisp and osascript's programs
  taken out of them.
- pi watched as well, through an extension.
- `vigil-survey`: a session's objectives and subagents by its name. `vigil-graph`: its
  turns as a graph.
- A subagent that failed or was interrupted is said to be, and a running one says how
  far it has got.
- A call as one Embark target, wherever it shows.
- `vigil-running`: what a running command uses, reads and writes. A command inspected
  is shown with the scripts it names.
- `vigil-snapshot`: what changed after a prompt. `vigil-codebase`: where a repository is
  changing. `vigil-magit`: what is behind a change, in Magit.
- What each command changed, from a snapshot kept before and after it.
- `vigil setup`, which puts everything in place with one command, and `vigil doctor`,
  which says what is in place.

[Unreleased]: https://github.com/dangom/vigil/compare/v0.11.0...HEAD
[0.11.0]: https://github.com/dangom/vigil/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/dangom/vigil/compare/v0.9.0...v0.10.0
[0.9.0]: https://github.com/dangom/vigil/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/dangom/vigil/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/dangom/vigil/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/dangom/vigil/compare/v0.5.3...v0.6.0
[0.5.3]: https://github.com/dangom/vigil/compare/v0.5.2...v0.5.3
[0.5.2]: https://github.com/dangom/vigil/compare/v0.5.1...v0.5.2
[0.5.1]: https://github.com/dangom/vigil/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/dangom/vigil/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/dangom/vigil/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/dangom/vigil/compare/v0.3.1...v0.4.0
[0.3.1]: https://github.com/dangom/vigil/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/dangom/vigil/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/dangom/vigil/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/dangom/vigil/releases/tag/v0.1.0
