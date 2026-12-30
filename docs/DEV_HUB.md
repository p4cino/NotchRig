# Dev Hub

The Dev Hub takes a ticket from Jira to working code without leaving the notch:

**Jira ticket → `git worktree` → OpenSpec proposal → your review → implementation by an AI agent**

It consists of three plugins. All are on by default, and each can be turned off on its own in
*Settings › Plugins*. If a step needs a plugin that is off, the notch says which one.

| Plugin | Module | Does |
| --- | --- | --- |
| Jira | `PluginJira` | Lists your tickets, loads their details, starts a run |
| Worktrees & OpenSpec | `PluginWorktreeOpenSpec` | Creates worktrees, runs `openspec`, decides what the agent does next |
| AI Agents | `PluginAIAgents` | Runs the agent CLIs, shows logs, asks you to approve actions |

They share the library `DevHubCore` and never import one another. `NotchCore` knows nothing about
any of this.

## Requirements

| Tool | Tested with | Notes |
| --- | --- | --- |
| `git` | 2.43 | The repository needs a remote named `origin` |
| `openspec` | 2.4.2 | 2.4 or later. It needs Node 22.20 or later |
| `claude`, `agent` or `agy` | 2.1.358, 2026.12.23, 1.6.4 | Install and sign in to at least one |

An app started from Finder does not see your shell's `PATH`. Notch Hub therefore also looks in the
usual places (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, …). Add other folders, such as
the one of a Node version manager, under *Extra tool folders*. Worktrees & OpenSpec and AI Agents
each have their own list. Your shell profile is never executed.

## Set up

1. **Jira:** enter the site (`example.atlassian.net`), your email and an
   [API token](https://id.atlassian.com/manage-profile/security/api-tokens). The default filter is
   `assignee = currentUser() AND resolution = Unresolved ORDER BY updated DESC`.
2. **Worktrees & OpenSpec:** connect each Jira project to a repository.
3. Open the Jira tab, choose the mode and the runner, and press **Run**.

## Keychain schema

The Jira API token is the only secret Notch Hub stores.

| Attribute | Value |
| --- | --- |
| Class | Generic password (`kSecClassGenericPassword`) |
| Service | `dev.notchhub.jira` |
| Account | `<email>@<host>`, for example `me@example.com@example.atlassian.net` |
| Label | `Notch Hub (dev.notchhub.jira)` |
| Synchronizable | `false`: never sent to iCloud Keychain |
| Accessible | `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` |
| Data | The token as UTF-8 |

- Each site and email pair has its own item, so switching accounts never sends a token to the wrong
  site.
- macOS ignores *Accessible* for items in the login keychain file, which unsigned builds use. It is
  set for signed builds that move to the data protection keychain (epic E8).
- While the plugin is on, the token is also kept in memory after its first use. It is never written
  to preferences or logs.
- Until the app is signed, macOS may ask for permission again after every rebuild.

To inspect or delete the item without Notch Hub:

```bash
security find-generic-password -s dev.notchhub.jira
security delete-generic-password -s dev.notchhub.jira -a me@example.com@example.atlassian.net
```

New features use their own service name, `dev.notchhub.<feature>`.

## Repository mapping

Stored as JSON in the plugin's preferences. It contains no secrets.

| Field | Example | Rules |
| --- | --- | --- |
| `projectPrefix` | `APP` | Prefix of the issue key: `A–Z`, `0–9`, `_` |
| `localRepoPath` | `~/Developer/app` | Absolute path of a normal clone |
| `baseBranch` | `main` | Letters, digits and `. _ / -` |
| `worktreesRoot` | `~/Developer/app-worktrees` | Absolute path, not the repository itself; blank defaults to `<parent>/<repo>-worktrees` |
| `postWorktreeHook` | `pnpmInstall` | Optional; one of the values below |
| `copiedFiles` | `[".env"]` | Optional; relative paths of files that Git ignores |

```json
{
  "projectPrefix": "APP",
  "localRepoPath": "~/Developer/app",
  "baseBranch": "main",
  "worktreesRoot": "~/Developer/app-worktrees",
  "postWorktreeHook": "pnpmInstall",
  "copiedFiles": [".env"]
}
```

**Hooks.** A hook runs once in each new worktree. The list is fixed in code, including every
argument, so a configuration cannot introduce a command of its own:

| Value | Command |
| --- | --- |
| `pnpmInstall` | `pnpm install --frozen-lockfile` |
| `npmCleanInstall` | `npm ci` |
| `yarnInstall` | `yarn install` |
| `bunInstall` | `bun install --frozen-lockfile` |
| `uvSync` | `uv sync` |
| `bundleInstall` | `bundle install` |
| `swiftPackageResolve` | `swift package resolve` |

Package managers run the project's own install scripts. Choose a hook only for repositories you
trust.

**Copied files.** A file is copied only if Git ignores it in the worktree, so an agent cannot commit
it by accident. The agent can still read it: do not copy production credentials.

## What a run does

1. Fetches `origin/<base>` and creates `<worktreesRoot>/<KEY>` on the branch `feat/<KEY>-<slug>`.
   An existing worktree or branch of the ticket is resumed instead, even if the ticket was renamed.
2. Copies the ignored files and runs the hook. This happens once per worktree.
3. Runs `openspec init --tools claude,cursor,antigravity`, which is safe to repeat.
4. Runs the agent with `/openspec-propose <change>` and the ticket: summary, description, acceptance
   criteria and the latest 20 comments.
5. **Propose** stops here and shows *Review* in the notch. Read the proposal and press **Apply**, or
   edit the files first. **Propose + Apply** continues without waiting.
6. Runs the agent again with `/openspec-apply-change <change>`.

OpenSpec's propose workflow always ends after planning. That is why *Propose + Apply* is two agent
runs and not one prompt with two commands.

By default `openspec init` installs its skills for your user account (`~/.agents/skills`, with links
for each tool), not in the worktree. In the worktree it creates the folder `openspec/`, which belongs
in the ticket's commit.

**Off by default:**

| Setting | Effect when on |
| --- | --- |
| *Push the branch after a successful apply* | The agent is told to commit, then Notch Hub pushes the ticket's branch |
| *Change the ticket's status when a run starts* | Moves the ticket to the status you name |

Notch Hub never opens pull requests.

## Clean up a worktree

The bin button in the Worktrees tab runs:

```bash
git worktree remove -- <worktreesRoot>/<KEY>
```

- **The branch stays**, with all its commits. Running the ticket again continues from it.
- With uncommitted or untracked files, nothing is removed. The notch shows how many files would be
  lost, and only *Remove Anyway* adds `--force`.
- Files that Git ignores, such as `node_modules` or a copied `.env`, are removed without a question.
- A worktree folder you deleted by hand is noticed on the next run and created again.

To delete the branch too, once it is merged:

```bash
git branch -d feat/<KEY>-<slug>
```

## Runners

A runner is a template: an executable, an array of arguments and an output format. Add or change
runners in *Settings › Plugins › AI Agents*; no code is needed if the CLI speaks one of the three
known `stream-json` formats, and any other CLI can be added as a [custom agent](#custom-agents).
Only runners whose CLI executable is found on disk (in `PATH`, the standard tool folders, or *Extra
tool folders*) appear in the runner picker; uninstalled runners are marked *not installed* in
Settings.

| Runner | Command line |
| --- | --- |
| Claude Code | `claude -p --output-format stream-json --verbose --input-format stream-json --permission-prompt-tool stdio --permission-mode acceptEdits` |
| Cursor CLI | `agent -p --force --output-format stream-json -- {prompt}` |
| Antigravity CLI | `agy --mode auto --output-format stream-json -p={prompt}` |

- Each line in Settings is exactly one argument. `{prompt}` and `{directory}` are replaced inside
  that argument. Nothing is split, quoted or evaluated afterwards.
- **Claude Code** requires `--verbose` for `stream-json`. The prompt goes to standard input, because
  that is the only mode in which it can ask for permission and wait for the answer.
- **Antigravity** takes the prompt as the value of `-p`. In `agy -p --mode auto …`, the prompt would
  be `--mode`.

### Approve and Deny

Claude Code may edit files in the worktree. For anything else that needs permission, it stops and
asks. The request appears in the notch with critical priority and shows the complete command. The
agent waits until you answer. Your own Claude Code settings still apply, so commands you have
always allowed there do not ask.

**Cursor (`--force`) and Antigravity (`--mode auto`) do not ask.** They run commands on their own
with your user's rights. Use Claude Code when you want to approve each step.

### Custom Agents

For a CLI that is not in the table, add a **custom agent** in *Settings › Plugins › AI Agents ›
Custom Agents* (`PLG-DEV-07`). It has a name, an absolute path to the program, one **template per
argument**, and the names of the environment variables to pass through. The editor validates as you
type and shows a test render with made-up sample values; the test render starts nothing.

- **Placeholders:** `{ticket.key}`, `{ticket.title}`, `{ticket.description}`, `{prompt}` and
  `{worktree}`. `{{` and `}}` are literal braces. One template is exactly one argument; nothing is
  split, quoted, evaluated or re-read, and there is no shell. A value is capped at 100 000 bytes.
- **The `--` rule.** `{ticket.title}`, `{ticket.description}` and `{prompt}` are free text, so they
  may start an argument only after a lone `--` argument. Before `--`, attach them with an equals sign
  (`--prompt={prompt}`). `-p{prompt}` and `--{prompt}` are rejected. `{ticket.key}` and `{worktree}`
  are safe anywhere. Whether your CLI honours `--` or `--opt=value` is for you to check.
- **Environment:** only `PATH HOME USER LOGNAME LANG LC_ALL LC_CTYPE TMPDIR`, the names you list and
  the push guard. Library-injection and interpreter variables (`DYLD_*`, `LD_*`, `NODE_OPTIONS`,
  `BASH_ENV`, `GIT_SSH_COMMAND` and similar) cannot be listed. There is no standard input.
- **First run needs your approval.** A new or edited definition (a rename does not count) shows an
  approval in the notch with the exact command: the program, the working directory, each argument
  quoted on its own line with control and bidirectional characters written out, and the variable
  names. Deny or disable the plugin and nothing starts. Choosing `/bin/sh` or an interpreter as the
  program is allowed, because you wrote the command and see it.
- **Output:** each line becomes progress and the last lines become the result; exit status 0 is
  success. In the apply stage there is no ticket text, so `{ticket.title}` and
  `{ticket.description}` are empty there.
- Unlike Claude Code, a custom agent has no per-action approvals in the notch (only the first-run
  approval above): once approved, it runs with your user's rights.

## Security invariants

Changes to the Dev Hub must keep these true. Tests cover the ones marked ✓.

**Processes**

- ✓ Programs are started with an executable and an argument array, never through a shell. No API
  accepts a command line.
- ✓ Arguments with NUL bytes and oversized argument lists are refused.
- ✓ `GIT_DIR`, `GIT_CONFIG*` and similar variables are not inherited, and relative `PATH` entries are
  ignored.
- ✓ Cancelling, disabling the plugin or quitting sends `SIGTERM` to the program and everything it
  started. After disabling or cancelling, survivors get `SIGKILL` after 5 seconds.

**Git**

- ✓ Issue keys, branch names and paths are validated types. A key cannot contain a path, and a branch
  cannot start with `-`. Paths follow `--`, and refs are written in full where Git allows it.
- ✓ A folder or link that is not the ticket's own worktree is never reused or removed.
- ✓ Agents run with a push guard that makes `git push origin` fail.
- ✓ A custom agent's free-text placeholders can start an argument only after `--` or behind an `=`,
  decided from the template alone, so no ticket can change what an option is.
- ✓ A new or edited custom agent runs only after the exact command was approved in the notch.

**Untrusted text**

- ✓ Ticket text is data. It reaches an agent as one argument or one JSON line, marked as a quotation
  that it cannot end, and limited to 60,000 characters.
- ✓ JSON from Jira or an agent that is nested more than 64 levels deep is refused before decoding,
  because it could overflow the stack and crash the app.
- ✓ Control and bidirectional characters are removed before text from Jira or an agent is shown, so
  a command cannot look different from what it is.

**Credentials and network**

- ✓ The token is only in the Keychain and in memory.
- The token is sent only to the configured host, over HTTPS. Redirects are refused.
- ✓ Nothing is requested in the background: no Keychain, network or process access until you open a
  tab or press a button.

### What this does not protect against

- **An agent is not sandboxed.** It has your user's rights. The worktree keeps its changes apart from
  yours, but does not lock it in.
- **Prompt injection.** Anyone who can write in a ticket can try to influence the agent. The prompt
  tells it to ignore such instructions, which is not a guarantee. Review proposals, and be careful
  with *Propose + Apply* for tickets from outside your team.
- **The push guard is a guard rail.** It stops accidents. An agent could still push to an explicit
  URL.
- **Shared agent servers.** If you have configured Antigravity to use a shared background server,
  cancelling and the push guard may not reach work that runs there.

## Verified and open

- Custom agents were never run with a real CLI, and their editor and first-run approval card were never
  looked at in a running app; the rendering, validation and confirmation logic is tested with fakes and
  hostile text.
- The command lines, event formats and the approval protocol were checked against the real CLIs in
  the versions above, partly with a local stand-in for the model. A complete run against a paid model
  has not been done.
- The Keychain code and the views are compiled by CI on macOS but have no automated tests.
- The parsers skip events they do not know, so a CLI update should at worst hide details.
