# Security notes

- **The review only runs in private repositories.** It reads private repositories in both
  organisations, Jira and Confluence, and quotes what it finds in its comments, which anyone can
  read on a public repository. So the action fails the job in a public repository before it
  makes any token or starts Claude, even if the secrets have been made available there.
- **Every repository passes its secrets to this action.** Anyone who can push to `master` here
  can read them, and use the review's logins, in every repository that follows `master`. `master`
  is protected: a change needs a pull request approved by a code owner.
- **The actions this one uses are pinned to commit SHAs.** `actions/checkout` and
  `anthropics/claude-code-action` both run with the secrets. A tag such as `@v1` can be moved to
  other code by whoever controls that repository, and that code would then run in every review. A
  SHA can't be moved. Dependabot (`.github/dependabot.yml`) proposes updates as pull requests.
  Before merging one for claude-code-action, check which tools its tag mode adds (`src/modes/tag/index.ts`) against
  `--disallowedTools` in `action.yml`: tag mode once added `git diff` and `git log`, which write
  files with `--output`.
- **So are `actions/upload-artifact` and the findings validator's Python packages.** The
  validator runs after the review, in the same job, so it could read the job's secrets from the
  runner's memory. `scripts/findings-requirements.txt` pins each package with the sha256 of every
  wheel of its version, and pip installs with `--require-hashes` and `--no-deps`, so a wheel
  uploaded to the release later, or a new dependency, is refused. Dependabot proposes updates for
  these too.
- **No run or repository has the app's private key.** Anyone holding it could read
  every repository in both organisations. It's in AWS KMS, which signs the app's logins and never
  gives the key out. A run exchanges its GitHub OIDC token for a role that can only sign
  (`scripts/app-token.py`).
- **Only `review.yml` on `master` can sign.** AWS gives that role to pull request runs in either
  organisation whose job is that file's. A repository's workflow chooses its inputs but can't change
  or add steps to its job, so someone who can edit a workflow can start a review, but can't sign or
  get the app's tokens in a job of their own. Whoever can change `master` here can.
- **The Datadog API key never reaches Claude.** Only the last step, after the review, gets it,
  in exchange for the job's GitHub OIDC token, and it only sends to `api.datadoghq.com`. A
  leaked key can send data to Datadog but can't read anything from it. Datadog manages the exchanged
  key, and it may outlive the run.
- **Installations by other accounts are harmless.** Making the app installable by any account
  lets others install it on their own accounts. That gives this app read access to *their*
  repositories, never them access to ours. The action always asks for the redbubble or
  teepublic installation by name.
- **The review can't write outside the pull request it reviews.** The app is read-only. The only
  write-capable token is the run's `GITHUB_TOKEN`, scoped to that repository.
- **None of Claude's allowed tools may write a file, push or run arbitrary requests**, whatever
  the run's `GITHUB_TOKEN` can do (`contents: write` is opt-in: see
  [Resolving or minimising earlier findings](configuration.md#resolving-or-minimising-earlier-findings)). There's
  no `git push` or raw `gh api`, and `gh-review-threads` only resolves, replies to or hides
  Claude's own comments and sets its own labels. Check any tool you add for a way to write files:
  `git log`, `git diff` and `git show` write any file with `--output`, and a written
  `~/.gitconfig` makes the next git command run what it names. That's why CI doesn't allow them.
  `gh pr comment` isn't allowed either: its `--body-file` can post any readable file.
- **Tag mode's write tools are switched off.** `track_progress` puts claude-code-action in tag
  mode, which adds `--permission-mode acceptEdits` (file edits and commands such as `touch` and
  `mv` in the workspace) or `auto`, and git add, commit, rm and push tools. `action.yml` passes
  `--permission-mode default` after them, so the later flag wins, and denies those tools with
  `--disallowedTools`.
- **Claude Code ignores the configuration in the pull request.** The review runs in a checkout of
  the PR, so anyone who can open one controls its `.claude/settings.json`,
  `.claude/settings.local.json` and `.mcp.json`. Claude Code would run their hooks as shell
  commands (`SessionStart` ones before the model is asked anything), take their `env` (such as
  `NODE_OPTIONS` or `PATH`), and start their MCP servers, which claude-code-action approves by
  writing `enableAllProjectMcpServers` to the user settings. Any of these would run with the job's
  secrets, and code running in the job can read them all from the runner's memory, whatever
  Claude's tools allow. claude-code-action restores `.claude/` and `.mcp.json` from the PR's base
  branch first, but the base can be any branch the author has pushed, and a base-branch hook can
  call scripts the PR changes. So `action.yml` passes `--setting-sources user`, which loads only
  the user settings the action writes, never project or local ones, and `--strict-mcp-config`,
  which starts only the MCP servers the action passes with `--mcp-config` (its inline-comment and
  progress servers), never the repository's. The rules still have Claude read `CLAUDE.md` as a
  file. `scripts/test-config-isolation.sh` checks both flags against a repository whose hooks and
  MCP server each leave a marker file, with no login or network: run it after changing
  `claude_args`, and before merging a claude-code-action update, with the Claude Code version
  that update installs.
- **There's no long-lived Claude API key.** With workload identity federation, the job holds a
  short-lived Claude API token instead. `id-token: write` lets any step in the job request a
  GitHub OIDC token for the repository, for any audience: not only the Claude API, but anything
  that trusts the repository's tokens, such as a cloud role. Claude never gets that ability:
  claude-code-action deletes `ACTIONS_ID_TOKEN_REQUEST_URL` and `ACTIONS_ID_TOKEN_REQUEST_TOKEN`
  from the environment it starts Claude with (`base-action/src/parse-sdk-options.ts`), and the
  `/proc` and `--jq` limits below are a second layer. claude-code-action also keeps the OIDC token
  and the Claude API token it's exchanged for in `claude-workload-identity/` in the runner's temp
  directory while Claude runs, so `action.yml` denies `Read` in the whole temp directory (see
  below). Before merging a claude-code-action update, check that it still deletes those
  variables, and that it still keeps its token files under the runner's temp directory: if it
  moves them, update the `Read` deny to match. The other
  steps that see the variables are this action's own and the pinned actions. The IDs in
  `action.yml` aren't secret: see the next point.
- **Nobody outside our organisations can use our logins, or run reviews at our cost.** This
  repository is public, so anyone can call the action or the reusable workflow, copy them, or read
  the IDs in `action.yml` and the rules in
  [CI Bootstrapping](bootstrapping.md#6-claude-api-login-workload-identity-federation). None of that
  gets them in:
  - **The logins go by where the workflow runs, not whose action it is.** GitHub signs each OIDC
    token and sets its `repository_owner` to the calling repository's owner, also for a reusable
    workflow or a fork of this repository. The Claude API rule only accepts `redbubble` and
    `TeePublic`, and AWS and Datadog only accept those organisations' numeric IDs, so all three refuse
    anyone else's run. So it can't log in as the review's app, or read the rules or our repositories.
  - **Secrets come from the caller too.** Another owner's run has none of ours. GitHub bills its
    runner minutes to that owner.
  - **A pull request from a fork gets no OIDC token** in a public repository, whatever the
    workflow's permissions. `pull_request_target`, `workflow_run` and `issue_comment` workflows do
    run with the base repository's own permissions, so never give one `id-token: write` if it runs
    code or input from outside.

  Two things keep this true. Never accept a token for its `job_workflow_ref` alone: it names this
  repository's reusable workflow whoever calls it, so AWS checks the organisation's ID too. And the Claude API rule matches the organisations
  by name, so before renaming one, change the rule: someone else could then take the old name.
- **Any workflow in our organisations can use the Claude API login.** The rule checks only the
  organisation, not the repository, its visibility, the workflow or the branch. So anyone who can
  push a workflow to one of our repositories, or an action one uses in a job with
  `id-token: write`, can get a Claude API token for the review's workspace. We accept that for our
  own people. Datadog's mappings are narrower: only `claude-code-review.yml`
  and `claude-code-review-requested.yml`, on pull requests.
- **Claude can't read its environment, where the tokens are.** `action.yml` denies
  `Read` under `/proc`, which also covers `Glob`, `Grep` and symlinks to it, and `gh` and `gh-read`
  refuse a `--jq` program that reads the environment. Keep it that way for any tool you add: a
  command that can print its environment or read any file gives them away, and so does a helper
  that passes Claude's input to `gh api -F`, which reads a value starting with `@` as a file. The
  inline-comment tool posts any text. The GitHub tokens in the job expire when it ends, so a leak
  of one lasts for the rest of the job at most. That's why `contents: write` is opt-in.
- **Claude can't read the tokens on disk either.** The pull request's checkout keeps its
  credentials: claude-code-action fetches the PR head with them before it sets up its own. Those
  credentials stay active for the whole job. checkout v7 keeps its auth header in a file in the
  runner's temp directory, added with `includeIf` in `.git/config`, and claude-code-action only
  clears files added with `include.path`. claude-code-action then gives git `github_token`: through a
  credential helper that reads it from the environment or, when `allowed-bots` is empty, in
  `origin`'s URL in `.git/config` (`src/github/operations/git-config.ts`). So `action.yml`
  denies `Read` in the checkout's `.git/` and in the runner's temp directory. That directory also
  holds claude-code-action's token files and the files earlier steps wrote their outputs to, such
  as the Atlassian token. A `Read` deny doesn't stop git reading its own config,
  though, and Claude Code runs some read-only commands that `--allowedTools` doesn't name, such as
  `git remote -v` and `git config --get`, which print these credentials. So `action.yml` also
  denies `git config`, `git remote` and `git ls-remote`. `scripts/test-git-credentials.py` checks
  that with fake credentials: run it after changing `claude_args`. Before merging a
  claude-code-action or checkout update, check where they put credentials, and deny `Read` there.
- **git ignores directories in the pull request that look like a git directory.** Every directory
  in the checkout is the pull request's, and git takes one holding `HEAD`, `objects/`, `refs/` and
  a `config` as the repository when it runs there. That `config` can name commands git runs, such
  as `core.fsmonitor`, which runs whenever git reads the index, as `git ls-files` does, with the
  job's secrets. Claude can `cd` into such a directory and run the allowed `git ls-files`. Two
  layers stop this:
  - claude-code-action, since v1.0.275, writes `safe.bareRepository=explicit` to the global git
    config, and `core.fsmonitor=false` to the checkout's, before it starts Claude
    (`prepareGitForSession` in `src/github/operations/session-guard.ts`). Before merging a
    claude-code-action update, check that it still does.
  - The review step, whatever claude-code-action's version, sets `GIT_DIR` and `GIT_WORK_TREE`
    to the checkout, which stops git searching from where it starts. It also passes
    `safe.bareRepository=explicit`, `core.fsmonitor=false` and `core.hooksPath=/dev/null` with
    `GIT_CONFIG_*`, which win over any repository config. `scripts/test-git-isolation.sh` checks
    them with git alone: run it after changing that step's `env`.

  Local reviews need the same, as the container holds the engineer's own tokens. `run-local.sh`
  finds the repository with `safe.bareRepository=explicit`, so it refuses to start in or below
  such a directory, and `docker-compose.yml` passes the same three `GIT_CONFIG_*` settings to the
  container's git. The same test checks both.
- **A skip or review only passes the commit it looked at.** The check is reported on the commit
  the pull request event names, but the action reads the pull request from GitHub when it runs,
  and a re-run replays an old event. So if the PR's head is no longer that commit, the job fails:
  otherwise a re-run of an old run, after its branch had moved, would pass that commit on what the
  PR holds now, and any other PR with that head would inherit the pass. The newer head is
  reviewed by the run its push starts. With the label-only workflow, where a push starts none,
  remove the review label and add it again. After a `[skip ci]` commit, push another without it:
  GitHub starts no `pull_request` run, labeled or not, while the PR's head commit has it. GitHub
  can be slow to show a push in the pull request: the step reads it 4 times over 15 seconds, and
  if the run for the new head still fails, re-run it.
- **The read-only tokens are in Claude's environment**, so the helpers it runs can use them. The
  app's tokens expire within an hour, and are revoked once the review step or the job ends. The Atlassian
  access token isn't revoked: it lasts its full hour.
- **The Atlassian client secret never reaches Claude.** Only the hour-long access token made from
  it does, so a leaked token reads what `claude-review-readers` can see for an hour at most.
  Keep that group's access to what reviews need. The client secret is long-lived, and any
  workflow that can read the org secret can use it, so limit it to the repositories that use the
  review where practical, and replace it if it may have leaked.

## Why `gh-read`

Claude's permission checker rejects any command that expands a variable, so Claude can't run
`GH_TOKEN=$TP_READ_TOKEN gh api ...`, and the action resets `GH_TOKEN` to the run's
`GITHUB_TOKEN` before starting Claude. `gh-read` takes a `gh api` path and picks the read-only
token itself from the organisation in it (`repos/redbubble/...` or `repos/teepublic/...`, in any
case), so no command Claude runs contains a token or a variable. It only sends GET requests and
allows only the flags a read needs (`-H`, `--jq`, `--template`, `--cache`, `-i`, `--paginate`,
`--slurp`, `--silent`, `-X GET`), because local reviews give it your own token. `-H` only sets an
`Accept` header for a GitHub JSON, raw, diff or patch response, and a `--jq` program can't read
the environment (`env`, `$ENV`), where the tokens are.

It also reads any other owner's repository, with the redbubble token, as long as it's public, so
the review can read the upstream release notes of a dependency a PR bumps. It checks the
repository's visibility first: in CI the app's token can't see private repositories outside the
two organisations anyway, but locally your own token may. The review reads them this way rather
than with `WebFetch`, so every request still goes only to `api.github.com`, where whoever owns
the repository can't see what was asked. The path can't contain `..` or `%`, which could move a
request out of the repository it names.

Outside redbubble and teepublic, it refuses release-asset downloads (`releases/assets`). Each
asset's download count is public, so a prompt injection could otherwise send data to whoever owns
the repository by choosing which assets to download. The release itself, with its notes, is still
readable.

`gh pr` and `gh issue` go through [`bin/gh`](../bin/gh), first on Claude's PATH. It refuses `--repo`,
URLs and `repo:`, `org:` or `user:` search qualifiers, and always talks to github.com, so those
commands only reach the repository under review. Without it, they would read another owner's
private repository with your token, or send a request to any host. Other repositories go through
`gh-read`. `gh pr list` only takes plain words: gh wraps its search in parentheses before adding
the repository, so parentheses, quotes, qualifiers or `OR` in any of its arguments could search
every repository the token can see.

## Why `atlassian-read`

The review reads the Jira issues and Confluence pages a PR refers to, so it can check the change
does what the issue asks. It can't use an Atlassian MCP server, which needs someone to log in.
Instead it uses a service account's OAuth credential (see
[Atlassian service account](bootstrapping.md#5-atlassian-service-account)). A step before Claude exchanges the
client ID (in [`action.yml`](../action.yml)) and the client secret (an organisation secret, passed
as `atlassian-client-secret`) for an access token that lasts an hour, and only that token is
passed to Claude, as `ATLASSIAN_READ_TOKEN`. There's no login, approval or refresh token: each
run asks for a new token. If the secret is missing or Atlassian refuses it, the step warns and
the review runs without Jira and Confluence.

Claude passes it a reference, never a URL: `atlassian-read jira PROJ-123` or
`atlassian-read confluence <page ID or URL>`. The script builds each request itself, for
Articore's site only (its cloud ID is in the script), and only sends GETs. It turns the issue or
page into text, cuts it at 20,000 characters, and marks it as untrusted content. Locally it uses
your own scoped API token, with basic auth and `ATLASSIAN_EMAIL`, since personal tokens need it;
in CI it sends the access token as a Bearer token.

## Why `gh-review-threads`

Reading and resolving review threads needs GraphQL, and allowing `gh api graphql` would let Claude
run any mutation with the run's write-capable `GITHUB_TOKEN` (close or edit PRs, post reviews).
`gh-review-threads` only lists the PR's threads, and resolves or replies to threads on it that a
Claude reviewer opened. Every command only acts on the PR under review, which `action.yml` passes
in `REVIEW_PR` from the run's event, so a prompt injection can't make it change another PR. It only
accepts thread IDs shaped like GraphQL node IDs, and sends every string to gh with `-f`: with `-F`,
gh reads a value starting with `@` as a file. The only `-F` is the PR number, which GraphQL needs
as an integer and which must first equal `REVIEW_PR`. When the workflow doesn't have `contents:
write`, `resolve` hides the thread's first comment as resolved instead (see [Resolving or
minimising earlier findings](configuration.md#resolving-or-minimising-earlier-findings)).

It also covers two other PR changes the review makes, for the same reason (the alternatives are
raw GraphQL and `gh pr edit`, which can change anything about the PR):

- `hide-summaries` hides earlier Claude summaries as outdated, so only the latest one stays
  expanded. A summary is a comment by a Claude reviewer with a line starting `Rules applied: `,
  which every summary ends with (in a collapsed block from rules v0.15).
- `labels` sets the PR's `claude-review:*` labels (`important`, `security`, `rollback-risk`,
  `needs-tests`, `performance`, `cost`, `rules-weakened`) to the ones that match its open
  findings, creating any the repository doesn't have yet. It never adds or removes other labels. When
  to apply each is in the rules. It also creates `claude-review:nofix` in the repository, for
  people to put on a pull request whose findings shouldn't be fixed or followed up automatically.
  Claude can't add or remove that one.
