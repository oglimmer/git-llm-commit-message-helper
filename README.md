# git-llm

AI-powered commit messages using either Simon Willison's [`llm`](https://llm.datasette.io/en/stable/) CLI or Anthropic's [`claude`](https://claude.com/claude-code) CLI (Claude Code in headless mode).

## Install

Requires: zsh, git, and at least one backend ([llm](https://llm.datasette.io/en/stable/) or [claude](https://claude.com/claude-code))

```sh
# Copy or symlink somewhere on your PATH as "git-llm"
cp git-llm.sh /usr/local/bin/git-llm
chmod +x /usr/local/bin/git-llm
```

## Usage

```sh
git llm                   # select files if needed, then commit with an AI message
git llm --ask             # review the message before the commit
git llm -b claude         # use the claude CLI instead of llm
```

- **All changes are staged:** commits right away.
- **Some changes are not staged:** opens a dialog with all changed and new files.
  Select files with `space` (or `a` for all), then press `enter` to commit or `q`
  to cancel. Cancel does not change your staged files.

Options:

```
-y, --yes         Never open the dialog; commit only what is staged (alias: --no-ask)
-a, --ask         Ask y/e/n before the commit
-e, --edit        Open message in editor before the commit
-b, --backend B   Backend: llm | claude
-m, --model M     Use a specific model (llm -m / claude --model)
```

The backend defaults to `$GIT_LLM_BACKEND` if set, otherwise whichever of
`llm` / `claude` is installed (in that order). With `-b claude` the model
flag accepts Claude aliases like `sonnet`, `opus`, or `haiku`.

## Tip: git alias

```gitconfig
[alias]
    ai = !git llm -b claude
```

Then just run `git ai`.

## AI code review (GitHub Actions)

`.github/workflows/ai-review.yml` reviews pull requests via
[oglimmer/review-action](https://github.com/oglimmer/review-action).
It requires an `OPENAI_API_KEY` repository secret.
