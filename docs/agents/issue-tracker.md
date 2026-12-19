# Issue tracker: Local Markdown (own repo)

Issues and specs for this repo live as markdown files in `.scratch/`. `.scratch/` is a git repo of its own, ignored by this project, so ticket state stays put while you switch branches, rebase or edit older revisions, and every workspace sees the same copy.

## Conventions

- One feature per directory: `.scratch/<feature-slug>/`
- The spec is `.scratch/<feature-slug>/spec.md`
- Implementation issues are one file per ticket at `.scratch/<feature-slug>/issues/<NN>-<slug>.md`, numbered from `01`, never a single combined tickets file
- Triage state is recorded as a `Status:` line near the top of each issue file (see `triage-labels.md` for the role strings)
- Comments and conversation history append to the bottom of the file under a `## Comments` heading

## The `.scratch` repo

- The real `.scratch/` lives in the main checkout, `/Users/yannvanhalewyn/code/jujutsu.nvim`. It is ignored through the project's `info/exclude`; never commit `.scratch` files to the project.
- In a new jj workspace or git worktree, link the shared copy before reading or writing tickets: `ln -s /Users/yannvanhalewyn/code/jujutsu.nvim/.scratch .scratch`. The symlink is ignored too.
- Commit ticket changes inside `.scratch`, not the project: `git -C .scratch add -A && git -C .scratch commit -m "<what changed>"` (for example `tickets: tabs-and-panes 01-06` or `status: tabs-and-panes/03 review`). Commit after publishing tickets and after changing a status. When a commit fails on `index.lock`, another agent is committing: retry.

## When a skill says "publish to the issue tracker"

Create a new file under `.scratch/<feature-slug>/` (creating the directory if needed), then commit it in `.scratch`.

## When a skill says "fetch the relevant ticket"

Read the file at the referenced path. The user will normally pass the path or the issue number directly.

## Wayfinding operations

Used by `/wayfinder`. The **map** is a file with one **child** file per ticket.

- **Map**: `.scratch/<effort>/map.md` (the Notes / Decisions-so-far / Fog body).
- **Child ticket**: `.scratch/<effort>/issues/NN-<slug>.md`, numbered from `01`, with the question in the body. A `Type:` line records the ticket type (`research`/`prototype`/`grilling`/`task`); a `Status:` line records `claimed`/`resolved`.
- **Blocking**: a `Blocked by: NN, NN` line near the top. A ticket is unblocked when every file it lists is `resolved`.
- **Frontier**: scan `.scratch/<effort>/issues/` for files that are open, unblocked, and unclaimed; first by number wins.
- **Claim**: set `Status: claimed` and save before any work.
- **Resolve**: append the answer under an `## Answer` heading, set `Status: resolved`, then append a context pointer (gist + link) to the map's Decisions-so-far in `map.md`.
