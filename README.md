# Scriptorium for Codex

A provider plugin for [Scriptorium](https://github.com/KadaXuanwu/Scriptorium): it runs the queue's workers on
OpenAI's Codex CLI (`codex`) with a ChatGPT plan.

**Status: its hooks work with the real tool, and one small ticket has run through it, from the queue to its merged pull request.** Checked on 2026-12-12 against
codex-cli 0.177.3 on Windows with a ChatGPT Plus plan ([Proven and not](#proven-and-not)). A worker runs on Codex when
its account is a Codex account, beside workers on another coding tool in the same project (Scriptorium's
`docs/QUEUE.md`, Settings, `accounts.<name>.provider`).

## What it needs

- Codex CLI on the PATH: `codex --version` answers. Install it with `npm install -g @openai/codex` or OpenAI's
  installer. The plugin starts the native `codex.exe`, never npm's `codex.cmd` or `codex.ps1`.
- A sign-in with ChatGPT: `codex login` in a terminal, or the page's sign-in for an account of its own.
- `gh` signed in, and git able to push, for the owner's user: the runs ask to run those outside Codex's sandbox
  ([Permissions](#permissions)).
- Scriptorium with provider plugins (its `docs/PLUGINS.md`, A provider), with the hook `GetProbe`.

## Use it

1. Add the plugin to one project's `scriptorium.json`, after its other plugins:

   ```json
   "codex": {}
   ```

   Scriptorium lists the plugin by name. A Scriptorium from before that needs the source in the entry:
   `{ "source": "https://github.com/KadaXuanwu/Scriptorium-Codex" }`.

2. Run Scriptorium's `setup.ps1` for that project again. It installs the plugin, and the workers of every project on
   the PC can then run on it.
3. On the page's Accounts tab, add an account and pick Codex as its coding tool, then sign it in. The account's folder
   (`~/.codex-<account>`) is its `CODEX_HOME`: its own `auth.json` and `config.toml`. An account with no folder is the
   command-line login, `~/.codex` (or the PC's `CODEX_HOME`).
4. Put a worker on that account. It runs on Codex from its next job.

## What it does

| Hook | What |
| ---- | ---- |
| `GetCommand` | `codex exec --json` with the model, its effort, the sandbox, the reviewer and the compact size as `-c` settings; `codex exec resume <session>` for a held one |
| `ReadRun` | The run's end from its log: the session (the `thread_id`), whether it ended, its error and why (a model the plan lacks, the plan's usage limit, no work done), its last message, and the numbers for the history |
| `GetProbe` | Runs `probe.ps1`: asks `codex app-server` for the plan's rate limits and the account. It asks the model nothing, so it costs no usage |
| `ReadProbe` | The 5 hours and the week from the probe's answer, and a login that cannot read them |
| `GetLogin` | The login's email and plan from the folder's `auth.json`, with no process started. A folder with no sign-in counts as signed out: a run there would print its error only to its errors, and its log would have no end |
| `SignIn`, `ReadSignIn` | `codex login` for the account's folder. It starts a sign-in server on localhost and prints the link, which the page shows. Open it in a browser on the same PC |
| `SignOut` | `codex logout` for an account's own folder; never the command-line login |
| `ReadStep` | The command a run starts (without the shell around it), the files it edits, its MCP or web calls |
| `ReadEnd` | Why a run ended: its error, or its last message |

`models.json` holds the models, which one a complexity runs on, and the plan's two windows: `five_hour` and `week`,
by the length that `codex app-server` gives each (300 and 10080 minutes). The efforts are Codex's `low` to `max`; its
`ultra` (it starts subagents by itself) and `persistent` are left out. The compact size is
`model_auto_compact_token_limit`, under the models' 272,000-token context.

## Permissions

A run is in Codex's sandbox (`workspace-write`) with approval on request, and Codex's own reviewer answers each
request with nobody there (`approvals_reviewer=auto_review`, what `--approve-for-me` sets).

- The checkout's `.git` is writable inside the sandbox, so `git add`, `commit` and `rebase` need no request. So is the
  worker's copy of a job in another repo, where the run writes its progress.
- No stored credential reaches the sandbox: git over https fails (`SEC_E_NO_CREDENTIALS`) and `gh` finds its token
  invalid. The run's playbook (`PLAYBOOK.md`) therefore tells it to run `gh` and git's network commands with escalated
  permissions from the start, and the reviewer allows them. Each request is one more request to the reviewer's model.
- The commands that the base and the plugins allow (`Run.Commands`) are not turned into Codex rules yet: the reviewer
  answers for them too.
- The settings are passed as `-c`, so the owner's `config.toml` is never written.

## What Codex does not give

| Feature of the base | With Codex | So |
| ------------------- | ---------- | -- |
| A usage reading inside a run's log | `exec --json` holds none | A worker reads the usage with the probe: before it takes a job, every few minutes while a run works, and when a run ends |
| A cost in money, a cap for one run, an advisor | None | Left out |
| A compaction of a held session | Only inside a run | A held session resumes whole |
| MCP servers of the plugins | Only as `-c mcp_servers.<name>...` | Not handed over yet. The worker's log names each one |
| The reset that a refusal names | Free text ("try again at 3:05 PM") | Not read: the probe gives each window's reset |

## Proven and not

Proven with codex-cli 0.177.3 on Windows, a ChatGPT Plus plan, on 2026-12-12:

- A run's log: the session, the commands, the last message, the turn's usage.
- A resume with `exec resume` and a new prompt: the same session id.
- Through the plugin's hooks, with the playbook's sandbox rule in the prompt and a space in the checkout's path: a run
  that wrote a file and committed it inside the sandbox, with no request, then ran `gh api user` and `git ls-remote`
  on a private repo with escalated permissions, which the reviewer allowed; then its resume.
- The probe: the 5 hours and the week of a signed-in login, and the refusal of a signed-out folder; and the plugin
  loaded by Scriptorium's own loader, with its `models.json` checked and the probe run by the base.
- A model the plan lacks, in the program's own words.
- A whole ticket of size S on GPT-6 Luna, from a worker's logon task, on 2026-12-12: the run read the ticket, edited
  the README, ran the checks, pushed and opened its pull request in 11 minutes, and the merger merged it. Its log
  showed one Windows PowerShell trap: a `gh --jq` filter with `"OWNER"` inside lost its double quotes on the way to
  `gh`, three times.

Not proven:

1. The plan's usage limit in a run: the wordings are from the program's own strings.
2. A run held at the limit and resumed after the reset.
3. The page's sign-in of a new account, and an account folder with no `config.toml` (the owner's has
   `[windows] sandbox = "elevated"`).
4. A worker on macOS or Linux, whose input may be a pipe: `codex exec` reads its input when it is one, and a pipe
   that never closes would make it wait for ever. On Windows the logon task's worker ran fine.
5. macOS and Linux, and PowerShell 7 outside this repo's CI.

## Test

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File plugin.test.ps1
```

It prints `ok` or throws. It needs no Codex and no network.
