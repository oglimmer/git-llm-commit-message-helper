# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

`git-llm` is a single-file zsh script (`git-llm.sh`) that generates AI-powered git commit messages. It pipes `git diff --cached` into one of two backends — Simon Willison's [`llm` CLI](https://llm.datasette.io/en/stable/) or Anthropic's `claude` CLI in headless print mode (`claude -p`) — and commits with the suggested message (review is optional via `--ask` / `--edit`).

## Installation

The script is meant to be installed as a git subcommand. When placed on `$PATH` as `git-llm` (or symlinked), it can be invoked as `git llm`.

## How It Works

1. Resolves the backend (`-b`/`--backend` flag, `$GIT_LLM_BACKEND`, or auto-detect: `llm` first, then `claude`) and validates prerequisites: backend CLI installed, inside a git repo, no unresolved conflicts, something to commit. If any change is not staged (and mode is not `--yes`), opens a full-screen file dialog and stages the selection
2. Warns if diff exceeds 5000 lines
3. Builds a prompt including: staged file list, diff stat, last 5 commit messages, and formatting rules
4. Pipes the full staged diff to the backend (`llm "$prompt"` or `claude -p "$prompt"`) with the prompt, streaming output to terminal
5. Extracts the commit message (last non-empty, non-comment line from LLM output); aborts with an error if no usable line is found
6. Based on mode, commits directly (default and `--yes`), opens an editor (`--edit`), or asks user to confirm/edit/abort (`--ask`)

## Key Design Decisions

- **zsh-only**: Uses zsh features like `${choice:l}` for lowercase conversion and `typeset -a` arrays
- **Temp file cleanup**: Uses a trap-based cleanup pattern with `_cleanup_files` array
- **File dialog**: Pure zsh, no fzf dependency. The selection stays in memory until the user confirms, so cancel never touches the index. Partly staged files (`~`) keep their staged hunks unless toggled
- **Multi-line commit support**: Final commit uses `git commit -F` with a temp file rather than `-m` to handle multi-line messages
- **LLM prompt structure**: Instructs the LLM to prefix analysis with `#` comments and put the actual commit message on the last line, making extraction reliable via `grep -v '^#'`
