# Playbook: Codex

What a run on Codex adds to Scriptorium's `PLAYBOOK.md`. A name in brackets is a part of that playbook.

**The rules file.** The project's rules file is `AGENTS.md`; in a project that has none, `CLAUDE.md`. Codex loads
`AGENTS.md` into your context: do not read it again (step 2). Read a `CLAUDE.md` that stands alone in step 2. In a job
in another repository (`PLAYBOOK-repo.md`), this repo's rules file is in an added folder, so it is not in your
context: read it in step 2.

**One shell.** On Windows your shell is Windows PowerShell (One shell): chain commands with `;`, never with `&&`.
Windows PowerShell drops a double quote inside an argument to a program, so a `gh --jq` filter or a `git` argument
with `"` in it reaches the program broken. Filter `gh` output in PowerShell instead (`gh api ... | ConvertFrom-Json |
Where-Object { $_.author_association -eq 'OWNER' }`), and put a text with double quotes in a file that the command
reads (`--body-file`, `-F`).

**The sandbox.** Your commands run inside a sandbox that can write to your checkout and its `.git`, has no network
and reaches no stored credential. So `git add`, `commit`, `rebase` and the other local git commands run inside it.
Run every `gh` command and git's network commands (`push`, `fetch`, `pull`, `ls-remote`) with escalated permissions
from the start, with a one-line reason: in the sandbox they fail and cost a turn. Codex's reviewer answers each
request with nobody there. When it says no, do not ask again for the same command: find another way, or end the run
and say what was refused.

A command that the sandbox refuses ("Access is denied", "Permission denied", a socket "forbidden by its access
permissions"), such as a build tool or the Unity CLI, runs again with escalated permissions, alone in its call.

**Compaction.** Codex compacts your context when it grows large: the checkpoint's commit and `progress.json` are what
you find again after it (Checkpoints).

**No AI attribution anywhere:** no `Co-Authored-By`, no "Generated with" line, in commits, PR descriptions or
comments.
