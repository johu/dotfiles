# Global agent instructions

## Dotfiles git workflow

- Dotfiles are managed with dotbare via the `cfg` zsh alias.
- Apply this workflow only when the current worktree is the dotfiles repository.
  A separately cloned repository (for example `/home/johu/src/nvim`) uses its
  own `.git` directory and must be managed with ordinary `git`, even when it
  contains configuration files.
- For dotfiles repository git operations, always use `cfg`; do not run `git`
  directly against the dotfiles repo.
- Tool shells may not load zsh aliases and usually have no controlling tty, so
  `cfg` (dotbare) needs care when driven non-interactively:
  - Wrap the call in a pty, or interactive/fzf/zle code paths hang or emit
    `can't change option: zle`: `script -qec "zsh -ic 'cfg status'" /dev/null`.
  - Paged subcommands (`log`, `diff`, `show`) block on the pager forever in a
    non-tty shell — always add `--no-pager`, e.g.
    `script -qec "zsh -ic 'cfg --no-pager log --oneline -n 10'" /dev/null`.
  - Commit non-interactively with `-m` (short) or `-F <file>` (wrapped body);
    never rely on the editor opening.
- Before committing dotfiles, inspect recent history **filtered to the exact
  path being changed** — not just the repo-wide log — since the commit
  prefix does not always match the config directory name:
  `script -qec "zsh -ic 'cfg --no-pager log --oneline -n 20 -- <path>'" /dev/null`.
  Use the prefix found there verbatim; never guess or abbreviate it from the
  directory name (e.g. `~/.config/hypr/` commits use the `hyprland:` prefix,
  not `hypr:`).
- Many per-program dotfile commits follow a terse
  `program: lowercase action description` subject with no
  body (e.g. "alacritty: switch to tokyonight theme"). When
  matching this existing style, a body is not required even
  though the default guidance below asks for one.
- Commit messages must follow the 50/72 rule: the subject is at most 50
  characters, and every body line is at most 72 characters. Wrap the body by
  inserting real newlines; never write a paragraph as one long line and rely
  on the editor or terminal to soft-wrap it.
- Include a concise descriptive body explaining the change when committing.
- After every commit, run the wrap check (it must print nothing). It needs
  `--no-pager` and a pty, or it hangs:
  `script -qec "zsh -ic 'cfg --no-pager log -1 --pretty=%B'" /dev/null | awk 'NR==1 && length>50 {print "SUBJECT "length} NR>1 && length>72 {print NR": "length}'`
- Keep each commit focused on one topic. Split unrelated dotfile changes into separate commits.
- A feature/fix lands as one commit per topic (one per affected program's
  config tree, per the prefix convention above) — not one commit per
  intermediate working state. If building it involved false starts or a
  later pivot (e.g. approach A turned out not to work, switched to
  approach B), squash those into the final commit(s) before considering
  the work done: `cfg reset --soft <pre-feature-commit>`, re-stage per
  topic, and recommit — don't leave the abandoned approach's commits in
  history. Only squash commits that are still local/unpushed; squashing
  already-pushed commits needs a force-push and the same confirmation as
  any other history rewrite.
- Files that must reach other machines have to live under a path the dotfiles
  repo tracks (for example `~/.config/`). `~/docs` and `~/.local/bin` are not
  tracked, so helper scripts left there will not replicate.
- Amending or rebasing an already-pushed commit needs
  `cfg push --force-with-lease`; treat any push as outward-facing and confirm
  before rewriting published history.
