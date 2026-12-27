#!/bin/zsh
# -----------------------------------------------------------------------------
# git-llm: AI-powered commit message generator
# Backends:
#   llm    - Simon Willison's `llm` CLI: https://llm.datasette.io/en/stable/
#   claude - Anthropic's Claude Code CLI in headless mode (`claude -p`)
# -----------------------------------------------------------------------------

set -euo pipefail

# --- Cleanup trap ---
typeset -a _cleanup_files=()
_saved_tty=""
cleanup() {
    close_screen
    for f in "${_cleanup_files[@]}"; do [[ -f "$f" ]] && rm -f "$f"; done
}
# Leave the file dialog's full-screen mode (no-op if it is not open).
close_screen() {
    if [[ -n "$_saved_tty" ]]; then
        printf '\e[?7h\e[?25h\e[?1049l' > /dev/tty
        stty "$_saved_tty" < /dev/tty
        _saved_tty=""
    fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# --- Helpers ---
dim()   { [[ -t 1 ]] && printf '\x1b[2m'; return 0; }
reset() { [[ -t 1 ]] && printf '\x1b[0m'; return 0; }
bold()  { [[ -t 1 ]] && printf '\x1b[1m'; return 0; }

die() { echo "error: $1" >&2; exit "${2:-1}"; }

# Open $1 (a file) in the user's editor, then echo its contents.
edit_message() {
    local file="$1"
    local editor_cmd
    editor_cmd=$(git var GIT_EDITOR 2>/dev/null || echo "${VISUAL:-${EDITOR:-vi}}")
    eval "$editor_cmd" '"$file"'
    cat "$file"
}

# --- File dialog ---
# Parallel arrays, one entry per changed file.
typeset -a file_names=() file_codes=() file_orig=() file_sel=()
has_unstaged=false

# Fill the arrays from `git status`. Selection marks:
#   x = fully staged, ~ = partly staged, - = not staged
load_files() {
    local entry code mark
    local status_file
    status_file=$(mktemp)
    _cleanup_files+=("$status_file")
    git status --porcelain=v1 -z --no-renames --untracked-files=all \
        --ignore-submodules=dirty > "$status_file"
    while IFS= read -r -d '' entry; do
        code="${entry[1,2]}"
        case "$code" in
            DD|AA|U?|?U) die "unresolved merge conflict: ${entry[4,-1]}" ;;
            '??'|' '?)   mark='-'; has_unstaged=true ;;
            ?' ')        mark='x' ;;
            *)           mark='~'; has_unstaged=true ;;
        esac
        file_names+=("${entry[4,-1]}")
        file_codes+=("$code")
        file_orig+=("$mark")
        file_sel+=("$mark")
    done < "$status_file"
}

# Let the user pick files. Returns 0 for commit, 1 for cancel.
# The index is not touched here, so cancel leaves everything as it was.
pick_files() {
    local cur=1 top=1 total=${#file_names} note="" key rest rows i line label frame mark
    local -a picked full
    _saved_tty=$(stty -g < /dev/tty)
    stty -echo -icanon < /dev/tty
    printf '\e[?1049h\e[?25l\e[?7l' > /dev/tty   # alt screen, no cursor, no wrap

    while true; do
        picked=(${(M)file_sel:#[x~]})
        full=(${(M)file_sel:#x})
        rows=$(stty size < /dev/tty)
        rows=$(( ${rows%% *} - 6 ))
        if (( rows < 1 )); then rows=1; fi
        if (( cur < top )); then top=$cur; fi
        if (( cur >= top + rows )); then top=$(( cur - rows + 1 )); fi

        frame=$'\e[H\e[2J\e[1mSelect files to commit\e[0m'
        frame+=" (${#picked} of $total selected)"$'\r\n\r\n'
        for (( i = top; i < top + rows && i <= total; i++ )); do
            case "${file_codes[i]}" in
                '??'|*A*) label="new     " ;;
                *D*)      label="deleted " ;;
                *)        label="changed " ;;
            esac
            mark="${file_sel[i]}"
            if [[ "$mark" == '-' ]]; then mark=' '; fi
            line=" [$mark] $label ${(V)file_names[i]} "
            if (( i == cur )); then line=$'\e[7m'"$line"$'\e[0m'; fi
            frame+="$line"$'\r\n'
        done
        frame+=$'\r\n'"up/down move   space select   a all/none   enter AI commit   q cancel"
        frame+=$'\r\n'"[~] = only part of the file is staged   $note"
        printf '%s' "$frame" > /dev/tty
        note=""

        read -rk1 key < /dev/tty || return 1
        if [[ "$key" == $'\e' ]]; then
            # Arrow keys arrive as ESC [ A or ESC O A; a lone ESC cancels.
            rest=""
            if read -rk1 -t 0.1 rest < /dev/tty; then
                read -rk1 -t 0.1 rest < /dev/tty || true
                case "$rest" in
                    A) key=k ;;
                    B) key=j ;;
                    *) continue ;;
                esac
            else
                return 1
            fi
        fi

        case "$key" in
            k) if (( cur > 1 )); then cur=$(( cur - 1 )); fi ;;
            j) if (( cur < total )); then cur=$(( cur + 1 )); fi ;;
            ' ')
                case "${file_sel[cur]}" in
                    '~') file_sel[cur]='x' ;;
                    '-') if [[ "${file_orig[cur]}" == '~' ]]; then file_sel[cur]='~'; else file_sel[cur]='x'; fi ;;
                    x)   file_sel[cur]='-' ;;
                esac ;;
            a)
                mark='x'
                if (( ${#full} == total )); then mark='-'; fi
                for (( i = 1; i <= total; i++ )); do file_sel[i]="$mark"; done ;;
            $'\n'|$'\r')
                if (( ${#picked} > 0 )); then return 0; fi
                note="Select at least one file." ;;
            q) return 1 ;;
        esac
    done
}

# Make the index match the selection. Untouched files keep their staged state.
apply_selection() {
    local i
    local -a to_add=() to_reset=()
    for (( i = 1; i <= ${#file_names}; i++ )); do
        if [[ "${file_sel[i]}" == "${file_orig[i]}" ]]; then continue; fi
        case "${file_sel[i]}" in
            x) to_add+=("${file_names[i]}") ;;
            -) to_reset+=("${file_names[i]}") ;;
        esac
    done
    if (( ${#to_reset} )); then
        printf '%s\0' "${to_reset[@]}" |
            git --literal-pathspecs reset -q --pathspec-from-file=- --pathspec-file-nul
    fi
    if (( ${#to_add} )); then
        printf '%s\0' "${to_add[@]}" |
            git --literal-pathspecs add -A --pathspec-from-file=- --pathspec-file-nul
    fi
}

usage() {
    cat <<'EOF'
Usage: git llm [options]

Commit with an AI-generated message.

If all changes are staged, commits right away.
Otherwise opens a dialog to select the files to commit.

Options:
  -y, --yes         Never open the dialog; commit only what is staged (alias: --no-ask)
  -a, --ask         Ask [y]es/[e]dit/[n]o before the commit
  -e, --edit        Open the message in the editor before the commit
  -b, --backend B   Backend to use: llm | claude
                    (default: $GIT_LLM_BACKEND, else first of llm/claude found)
  -m, --model M     Model to use (passed to `llm -m` or `claude --model`)
  -h, --help        Show this help

Dialog keys:
  up/down (or k/j)  Move
  space             Select or unselect a file
  a                 Select all or none
  enter             Commit the selected files with an AI message
  q, esc            Cancel; nothing is changed
EOF
    exit 0
}

# --- Parse arguments ---
mode=auto     # auto | yes | prompt | edit
model=""
backend="${GIT_LLM_BACKEND:-}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes|--no-ask) mode=yes ;;
        -a|--ask)          mode=prompt ;;
        -e|--edit)         mode=edit ;;
        -b|--backend)
            [[ -z "${2:-}" ]] && die "--backend requires an argument"
            backend="$2"; shift ;;
        -m|--model)
            [[ -z "${2:-}" ]] && die "--model requires an argument"
            model="$2"; shift ;;
        -h|--help) usage ;;
        *) die "unknown option: $1" ;;
    esac
    shift
done

# --- Resolve backend ---
if [[ -z "$backend" ]]; then
    if command -v llm >/dev/null 2>&1; then
        backend=llm
    elif command -v claude >/dev/null 2>&1; then
        backend=claude
    else
        die "no backend found. Install llm (https://llm.datasette.io/en/stable/) or claude (https://claude.com/claude-code)"
    fi
fi

case "$backend" in
    llm)
        command -v llm >/dev/null 2>&1 || die "llm CLI not found. Install: https://llm.datasette.io/en/stable/" ;;
    claude)
        command -v claude >/dev/null 2>&1 || die "claude CLI not found. Install: https://claude.com/claude-code" ;;
    *)
        die "unknown backend: $backend (expected: llm, claude)" ;;
esac

# --- Preflight checks ---
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not inside a git repository"

# --- Select files (only if something is not staged) ---
if [[ "$mode" != yes ]]; then
    cd "$(git rev-parse --show-toplevel)"   # status paths are relative to the root
    load_files
    (( ${#file_names} )) || die "nothing to commit"
    if $has_unstaged; then
        [[ -t 0 && -t 1 ]] || die "some changes are not staged and there is no terminal for the dialog. Use --yes to commit only what is staged."
        if ! pick_files; then
            close_screen
            echo "Cancelled. Nothing changed."
            exit 1
        fi
        close_screen
        apply_selection
    fi
fi

if [[ -z "$(git diff --cached --name-only)" ]]; then
    die "no staged changes. Stage files with 'git add' first."
fi

# --- Diff size check ---
diff_stat=$(git diff --cached --stat | tail -1)
diff_lines=$(git diff --cached | wc -l | tr -d ' ')
if (( diff_lines > 5000 )); then
    echo "warning: large diff ($diff_lines lines). LLM may truncate. Consider committing in smaller chunks." >&2
fi

# --- Build prompt ---
last_commits=$(git log -5 --pretty=format:"- %s" 2>/dev/null || true)
staged_files=$(git diff --cached --name-only)

prompt="Below is a diff of all staged changes.

Staged files:
$staged_files

Diff stat: $diff_stat

For context, here are recent commit messages from this repo:
$last_commits

Generate a commit message for these changes following the style of the previous commits.

Rules:
- Begin your response with # Analysis:
- All analysis lines MUST start with # (they will be treated as comments).
- The LAST line of your response MUST be the commit message WITHOUT a # prefix.
- The commit message should be concise (ideally under 72 chars).
- Start with a lowercase verb in imperative mood (e.g. fix, add, update, refactor).
- IMPORTANT: The final commit message line must NOT start with #."

# --- Generate message ---
temp_output=$(mktemp)
_cleanup_files+=("$temp_output")

# Build the backend command. Both read the diff on stdin and take the prompt
# as an argument; `claude -p` is Claude Code's non-interactive print mode.
typeset -a backend_cmd
case "$backend" in
    llm)    backend_cmd=(llm);       [[ -n "$model" ]] && backend_cmd+=(-m "$model") ;;
    claude) backend_cmd=(claude -p); [[ -n "$model" ]] && backend_cmd+=(--model "$model") ;;
esac

dim
echo "generating commit message ($backend)..."
echo
git diff --cached | "${backend_cmd[@]}" "$prompt" | tee "$temp_output"
echo
reset

# --- Extract commit message (last non-empty, non-comment line) ---
# `|| true` so that grep finding no match (exit 1) doesn't trip `set -e`/pipefail
commit_message=$(grep -v '^[[:space:]]*#' "$temp_output" | grep -v '^[[:space:]]*$' | tail -1) || true

if [[ -z "$commit_message" ]]; then
    die "LLM did not produce a usable commit message"
fi

# Strip leading/trailing whitespace
commit_message=$(printf '%s\n' "$commit_message" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')

# --- Confirm / edit / abort ---
bold
echo "Commit message: $commit_message"
reset
echo

case "$mode" in
    auto|yes)
        echo "Committing..."
        ;;
    edit)
        temp_file=$(mktemp)
        _cleanup_files+=("$temp_file")
        printf '%s\n' "$commit_message" > "$temp_file"

        edited=$(edit_message "$temp_file")
        if [[ -z "$edited" ]]; then
            echo "Empty message — commit cancelled."
            exit 1
        fi
        commit_message="$edited"
        ;;
    prompt)
        while true; do
            printf "[y]es, commit  [e]dit  [n]o, abort: "
            read -r choice
            case "${choice:l}" in  # :l = zsh lowercase
                y|yes)
                    break ;;
                e|edit)
                    temp_file=$(mktemp)
                    _cleanup_files+=("$temp_file")
                    printf '%s\n' "$commit_message" > "$temp_file"

                    edited=$(edit_message "$temp_file")
                    if [[ -z "$edited" ]]; then
                        echo "Empty message — commit cancelled."
                        exit 1
                    fi
                    commit_message="$edited"

                    bold
                    echo "Commit message: $commit_message"
                    reset
                    echo
                    ;;
                n|no|q|quit)
                    echo "Aborted."
                    exit 1 ;;
                *)
                    echo "Please choose y, e, or n." ;;
            esac
        done
        ;;
esac

# --- Commit (use -F to handle multi-line messages properly) ---
temp_msg=$(mktemp)
_cleanup_files+=("$temp_msg")
printf '%s\n' "$commit_message" > "$temp_msg"

if git commit -F "$temp_msg"; then
    echo "Committed."
else
    die "git commit failed"
fi
