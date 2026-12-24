# Rulesets

What protects `main`, as the payloads GitHub's rulesets API takes. A ruleset is state only
GitHub holds: a clone shows none of it, and it is gone if the repository is made again or
forked. So the payloads are committed, and each file is the source of truth; what GitHub holds
is a copy of it.

| File | Ruleset | Protects |
|---|---|---|
| `main-protection.json` | `main-protection` | how a change reaches `main`: a pull request, squashed, once its checks pass |
| `main-history-protection.json` | `main-history-protection` | what nothing may do to `main`: delete it, rewrite it, or merge into it |

A ruleset's name says what it protects, never what it holds, so a name stays true when the rules
in it change.

There is no tag yet. The rulesets for tags come with the first one.

## Apply one, and read it back

The first time, a ruleset is made from its file. After that it is changed in place, never
deleted and made again: GitHub keeps each version of a ruleset, who changed it and when, for
180 days, and a ruleset made again starts that history over.

```sh
gh api repos/TylerVigario/pzmodprofiler/rulesets --method POST --input .github/rulesets/<file>.json
gh api repos/TylerVigario/pzmodprofiler/rulesets --jq '.[] | [.id, .name] | @tsv'
gh api repos/TylerVigario/pzmodprofiler/rulesets/<id> --method PUT --input .github/rulesets/<file>.json
```

Every parameter of every rule is written, those at GitHub's defaults included. GitHub fills a
parameter a payload leaves out with its default, and it has added new parameters to rules
before, to rulesets already applied as well as new ones; a payload naming only what it changes
would go on reading as the source of a state it no longer describes. So applied state is read
back whole and compared with the file, and a parameter GitHub has added shows as a difference,
to be decided and written in:

```sh
gh api repos/TylerVigario/pzmodprofiler/rulesets/<id> \
  --jq '{name, target, enforcement, bypass_actors, conditions, rules}' | jq -S . > applied.json
jq -S . .github/rulesets/<file>.json | diff - applied.json
```

The files hold only what the API takes; `id`, `source` and the dates are GitHub's. Read a
ruleset by its id, not through the old branch-protection API, which knows nothing of rulesets.

GitHub keeps a ruleset's rules in the order they were added, whatever order a payload gives,
so a rule taken out and put back goes last. The order means nothing to the ruleset, but the
file keeps GitHub's, so the two compare whole.

## main-protection.json

**`pull_request`, squash only, no approving review.** Only a merged pull request writes `main`.
One person maintains Mod Profiler, and nobody may approve their own pull request, so any
required count above zero would stop every change; the count is zero for that reason alone.
What carries the weight instead is the required checks. Squash only, because a merge commit's
second parent adds nothing to a linear history, and a rebase would put the branch's commits on
`main` as they are, where nothing checked their messages; a squash puts one commit there,
titled by the pull request's title, which is checked.

`require_extra_approval_for_unattributed_changes` asks one more approval of a pull request an
assistant opened that nobody is credited with, and does nothing while no approval is required.

**`required_status_checks`, one context for each assertion, and the branch up to date.** Each is
a job's `name:` in `.github/workflows`, required by that name, so a red check names what
failed. Each is pinned to GitHub Actions (`integration_id` 15368), so nothing else can answer
for it by posting a status of the same name. And a pull request merges only once its checks
have run against the `main` it lands on: two pull requests can each pass against an older
`main` and fail together.

| Context | Job |
|---|---|
| `Every Lua file compiles on Lua 5.1` | `ci.yml` |
| `The core does what its tests say` | `ci.yml` |
| `Every way the core is broken fails a test` | `ci.yml` |
| `The Workshop item is laid out as the game asks` | `ci.yml` |
| `The version and the licence agree wherever they are written` | `ci.yml` |
| `A release's zip packs the same each time` | `ci.yml` |
| `Every workflow and each action it runs are in actions.lock` | `ci.yml` |
| `Title is a Conventional Commit` | `commit-convention.yml` |
| `Decide the version and the changelog` | `release.yml`, the release's rehearsal |

A context that names no job that runs leaves every pull request waiting for an answer that
never comes, so to rename a job or add one: take its context out here and apply, merge the
change, put the new one in and apply, then read it back. `What landed on main is a
Conventional Commit` is never required: it runs after a merge, on `main`, and cannot run on a
pull request.

**`code_scanning`, CodeQL.** What gates is the findings, not the analysis jobs, which pass
whenever they ran: a pull request that brings a security alert of medium or above, or any
alert at error level, does not merge. Medium, because CodeQL rates a script injection in a
workflow as medium, so a gate at high would merge one. A false positive is dismissed with a
reason, never answered by lowering the threshold.

**No bypass actor.** Nothing writes `main` but a merge, the maintainer included.

## main-history-protection.json

**`deletion`, `non_fast_forward`, `required_linear_history`, and no bypass actor, ever.** An
exemption reaches every rule of the ruleset that lists it, so these sit apart from
`main-protection`: were anything ever exempted there, it must not reach them. Rulesets add up:
every write to `main` answers to both.

`required_linear_history` is not the same as turning merge commits off. The merge methods are
settings, turned back on by one call that leaves no record; the rule holds the shape against
them drifting back.

## Proving it bites

A ruleset can match its file, read as active, and still let through what it was written to
stop. So each is proven by an attempt, and the attempt is recorded where the change is:

- push a commit straight to `main`: refused;
- a pull request shows each required context, and does not merge until each passes;
- GitHub's log of what each rule decided
  (`gh api repos/TylerVigario/pzmodprofiler/rulesets/rule-suites`) names the ruleset that
  refused.

## Set by hand, not in a file

These have no ruleset to hold them, and some no API to write them; each is read back after it
is set.

- **The merge settings:** squash only, titled by the pull request's title, with no message.
- **The `workflow-lockfile` Actions policy**, in Settings, Actions, Policies: Require lockfile,
  all workflows, Active. Without it the lockfile binds only the workflows it records, and one
  added later runs whatever its tags point at; with it, a workflow the lockfile leaves out never
  starts. Proven by starting one that is left out: its run ends in a startup failure.
- **Which actions may run:** only GitHub's own, and each pinned to a full commit, which the
  lockfile's commits satisfy.
- **The workflow token** can read and nothing more by default, and cannot approve a pull request.
- **Copilot's auto-approval**, in Settings, Copilot, Code review: "Allow Copilot to approve pull
  requests" and "Allow Copilot approvals to count toward merge requirements" off. An approval
  from something that is not a person reads as reviewed when nobody was.
- **CodeQL's default setup** off: CodeQL runs from `.github/workflows/codeql.yml`, where its
  query suite is a line in a file.
- **Secret scanning with push protection, Dependabot's alerts and security updates, and private
  vulnerability reporting** on. The security policy and the issue forms send reports to the
  last of them.
