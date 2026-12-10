# ongoing: update and open every repo listed in the "Ongoing projects" Obsidian note.
#
#   ongoing         pick an editor, pull every repo that's on its default branch
#                   (in parallel), then open them all in list order
#   ongoing edit    open the project list in Obsidian
#
# Overridable via env:
#   ONGOING_FILE          project list (default: ~/Documents/Obsidian Vault/Ongoing projects.md)
#   ONGOING_ROOT          base dir repo paths are relative to (default: ~/dev)
#   ONGOING_DELAY         whole seconds to wait between opening windows (default: 1)
#   ONGOING_PULL_TIMEOUT  seconds before a pull is given up on (default: 60)

# Sets _ongoing_editor/_ongoing_editor_label. Only offers editors that are
# installed; with just one installed it's used without asking.
_ongoing_pick_editor() {
    local all_labels=("Cursor" "VS Code") all_cmds=("cursor" "code")
    local labels=() cmds=() missing=() sel=0 key i n

    for i in "${!all_cmds[@]}"; do
        if command -v "${all_cmds[i]}" &>/dev/null; then
            labels+=("${all_labels[i]}") cmds+=("${all_cmds[i]}")
        else
            missing+=("${all_labels[i]}")
        fi
    done
    n=${#cmds[@]}

    if (( n == 0 )); then
        echo "ongoing: neither Cursor (cursor) nor VS Code (code) is on PATH" >&2
        return 1
    fi
    if (( n == 1 )); then
        _ongoing_editor=${cmds[0]} _ongoing_editor_label=${labels[0]}
        printf '%s not found, using %s.\n' "${missing[0]}" "${labels[0]}" >&2
        return
    fi
    if [[ ! -t 0 ]]; then
        _ongoing_editor=${cmds[0]} _ongoing_editor_label=${labels[0]}
        return
    fi

    printf 'Open in: (↑/↓, enter)\n' >&2
    while true; do
        for i in "${!labels[@]}"; do
            if (( i == sel )); then
                printf '\e[2K  \e[1;36m❯ %s\e[0m\n' "${labels[i]}" >&2
            else
                printf '\e[2K    %s\n' "${labels[i]}" >&2
            fi
        done

        IFS= read -rsn1 key
        case "$key" in
            $'\e')
                IFS= read -rsn2 -t 0.05 key
                case "$key" in
                    '[A') (( sel = (sel + n - 1) % n )) ;;
                    '[B') (( sel = (sel + 1) % n )) ;;
                esac ;;
            k) (( sel = (sel + n - 1) % n )) ;;
            j) (( sel = (sel + 1) % n )) ;;
            c) sel=0; break ;;
            v) sel=1; break ;;
            '') break ;;
        esac
        printf '\e[%dA' "$n" >&2
    done

    _ongoing_editor=${cmds[sel]} _ongoing_editor_label=${labels[sel]}
}

_ongoing_read_list() {
    local file=$1 line
    local re='^[[:space:]]*([-*+][[:space:]]+)?`?([A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)+)`?([[:space:]].*)?$'

    _ongoing_repos=()
    while IFS= read -r line || [[ -n $line ]]; do
        [[ $line =~ $re ]] && _ongoing_repos+=("${BASH_REMATCH[2]}")
    done < "$file"
}

# Records what a background update is doing right now, for the progress display.
_ongoing_stage() {
    printf '%s\t%s\n' "$EPOCHSECONDS" "$2" > "$1.tmp" && mv -f "$1.tmp" "$1"
}

# Picks the useful line out of git's multi-line error output: the last
# fatal:/error: line, else the last non-empty line.
_ongoing_git_error() {
    local line pick="" last=""
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        last=$line
        [[ $line == fatal:* || $line == error:* ]] && pick=$line
    done <<< "$1"
    pick=${pick:-$last}; pick=${pick#fatal: }; pick=${pick#error: }
    printf '%s' "${pick:-unknown error}"
}

# Pulls one repo, but only when it's on its default branch with no local
# changes; any other branch is assumed to be work in progress and left alone.
# Reports progress through _ongoing_stage and prints a single
# "kind<TAB>message" result (kind: ok|info|warn|fail).
_ongoing_update() {
    local dir=$1 sf=$2 branch current gitdir out rc before after was="" notes=()
    local pull_timeout=${ONGOING_PULL_TIMEOUT:-60}

    _ongoing_stage "$sf" "checking current branch"
    gitdir=$(git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null) || { printf 'warn\tnot a git repo\n'; return; }
    current=$(git -C "$dir" branch --show-current 2>/dev/null)
    [[ -n $current ]] || { printf 'info\tdetached HEAD, left as is\n'; return; }

    # Ask origin every time: the local origin/HEAD is only set at clone time and
    # goes stale when the default branch is changed on the server.
    _ongoing_stage "$sf" "asking origin for its default branch"
    local cached remote_head line
    cached=$(git -C "$dir" symbolic-ref --short -q refs/remotes/origin/HEAD 2>/dev/null)
    cached=${cached#origin/}
    remote_head=$(timeout 20 git -C "$dir" ls-remote --symref origin HEAD </dev/null 2>/dev/null)
    while IFS= read -r line; do
        [[ $line =~ ^ref:\ refs/heads/(.+)[[:space:]]+HEAD$ ]] && { branch=${BASH_REMATCH[1]}; break; }
    done <<< "$remote_head"

    if [[ -n $branch && $branch != "$cached" ]]; then
        # Refresh the stale cache so git and editors agree on the default.
        notes+=("origin's default changed from ${cached:-unset} to $branch")
        git -C "$dir" show-ref -q --verify "refs/remotes/origin/$branch" &&
            git -C "$dir" remote set-head origin "$branch" &>/dev/null
    fi
    [[ -n $branch ]] || branch=$cached
    if [[ -z $branch ]]; then
        for branch in main master ""; do
            git -C "$dir" show-ref -q --verify "refs/heads/$branch" && break
        done
    fi
    [[ -n $branch ]] || { printf "warn\tcouldn't determine default branch, left on %s\n" "$current"; return; }

    local note
    for note in "${notes[@]}"; do was+="${was:+; }$note"; done
    [[ -n $was ]] && was=" ($was)"

    if [[ $current != "$branch" ]]; then
        printf 'info\ton %s, not the default (%s), left as is%s\n' "$current" "$branch" "$was"
        return
    fi

    _ongoing_stage "$sf" "checking for local changes"
    if [[ -n $(git -C "$dir" status --porcelain --untracked-files=no 2>/dev/null) ]] ||
       [[ -e $gitdir/MERGE_HEAD || -d $gitdir/rebase-merge || -d $gitdir/rebase-apply ]]; then
        printf 'warn\toutstanding work on %s, not pulled%s\n' "$branch" "$was"
        return
    fi

    _ongoing_stage "$sf" "pulling $branch (gives up after ${pull_timeout}s)"
    before=$(git -C "$dir" rev-parse -q HEAD 2>/dev/null)
    # Output goes to a file, not $(...): if the timeout fires, a leftover ssh
    # child could hold a pipe open and hang us anyway.
    timeout "$pull_timeout" git -C "$dir" pull -q --ff-only </dev/null &>"$sf.pull"; rc=$?
    out=$(<"$sf.pull")
    after=$(git -C "$dir" rev-parse -q HEAD 2>/dev/null)

    if (( rc == 0 )); then
        if [[ $before == "$after" ]]; then
            printf 'ok\t%s up to date%s\n' "$branch" "$was"
        else
            printf 'ok\t%s updated, %s new commit(s)%s\n' "$branch" \
                "$(git -C "$dir" rev-list --count "$before..$after" 2>/dev/null)" "$was"
        fi
    elif (( rc == 124 )); then
        printf 'fail\ton %s, pull timed out after %ss, may be behind origin%s\n' "$branch" "$pull_timeout" "$was"
    else
        out=$(_ongoing_git_error "$out")
        printf 'fail\ton %s, pull failed: %s%s\n' "$branch" "${out:-unknown error}" "$was"
    fi
}

ongoing() {
    local file=${ONGOING_FILE:-$HOME/Documents/Obsidian Vault/Ongoing projects.md}

    case "$1" in
        edit)
            ( xdg-open "obsidian://open?path=${file// /%20}" &>/dev/null & )
            return ;;
        -h|--help)
            sed -n '/^#/!q; s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
            return ;;
        "") ;;
        *)
            echo "ongoing: unknown argument '$1' (try --help)" >&2
            return 2 ;;
    esac

    [[ -f $file ]] || { echo "ongoing: project list not found: $file" >&2; return 1; }

    _ongoing_read_list "$file"
    (( ${#_ongoing_repos[@]} )) || { echo "ongoing: no repos listed in $file" >&2; return 1; }

    _ongoing_pick_editor || return 1

    # The rest runs in a subshell so its traps, exports and background jobs
    # stay out of your interactive shell (no "[1] 12345" job notices).
    (
        root=${ONGOING_ROOT:-$HOME/dev}
        delay=${ONGOING_DELAY:-1}
        editor=$_ongoing_editor label=$_ongoing_editor_label
        repos=("${_ongoing_repos[@]}")
        total=${#repos[@]}
        tmp=$(mktemp -d "${TMPDIR:-/tmp}/ongoing.XXXXXX") || exit 1
        tty=0; [[ -t 1 ]] && tty=1
        spin=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏) frame=0
        start=$EPOCHSECONDS

        trap 'rm -rf "$tmp"; (( tty )) && printf "\e[?25h"' EXIT
        trap 'printf "\n"; echo "ongoing: stopped. Updates already running finish in the background; windows not yet opened were skipped." >&2; exit 130' INT

        width=0
        for r in "${repos[@]}"; do (( ${#r} > width )) && width=${#r}; done

        export -f _ongoing_update _ongoing_stage _ongoing_git_error
        export ONGOING_PULL_TIMEOUT GIT_TERMINAL_PROMPT=0
        export GIT_SSH_COMMAND=${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o ConnectTimeout=15}

        # Start every update at once. setsid puts each in its own session so
        # Ctrl-C here can't kill a git pull halfway through.
        for i in "${!repos[@]}"; do
            dir=$root/${repos[i]}
            if [[ -d $dir ]]; then
                setsid -w bash -c '_ongoing_update "$1" "$2" > "$2.res"; mv -f "$2.res" "$2.done"' \
                    _ "$dir" "$tmp/$i" </dev/null &>/dev/null &
            else
                printf 'skip\tnot found in %s, skipping\n' "$root" > "$tmp/$i.done"
            fi
        done

        # Per-repo window state: "" waiting, opening, opened, skipped
        declare -a state printed
        next=0 phase=idle last_open=0 launch_t=0 launch_pid=0 cold=0 launched=0 drawn=0

        line_for() {
            local i=$1 kind msg t text sym col suffix
            if [[ -f $tmp/$i.done ]]; then
                IFS=$'\t' read -r kind msg < "$tmp/$i.done"
                case $kind in
                    ok)   sym=✓ col=32 ;;
                    info) sym=• col=34 ;;
                    warn) sym=! col=33 ;;
                    fail) sym=✗ col=31 ;;
                    *)    sym=- col=2 ;;
                esac
                case ${state[i]} in
                    opening) suffix=" · opening in $label…"; sym=${spin[frame]} col=36 ;;
                    opened)  suffix=" · opened" ;;
                    skipped) suffix="" ;;
                    *)       suffix=" · waiting its turn to open" ;;
                esac
                [[ $kind == skip ]] && suffix=""
                msg+=$suffix
            else
                t=$EPOCHSECONDS text="starting"
                [[ -f $tmp/$i ]] && IFS=$'\t' read -r t text < "$tmp/$i"
                sym=${spin[frame]} col=36 msg="$text… $(( EPOCHSECONDS - t ))s"
            fi
            local prefix="[$((i + 1))/$total] "
            local avail=$(( ${COLUMNS:-100} - ${#prefix} - width - 5 ))
            (( avail < 20 )) && avail=20
            (( tty && ${#msg} > avail )) && msg="${msg:0:avail-1}…"
            printf '%s\e[1m%-*s\e[0m  \e[%sm%s\e[0m %s' "$prefix" "$width" "${repos[i]}" "$col" "$sym" "$msg"
        }

        footer() {
            local busy=0 opened=0 i
            for i in "${!repos[@]}"; do
                [[ -f $tmp/$i.done ]] || (( busy++ ))
                [[ ${state[i]} == opened ]] && (( opened++ ))
            done
            if (( $1 )); then
                printf '\e[2mDone in %ss. Opened %d of %d in %s.\e[0m' "$(( EPOCHSECONDS - start ))" "$opened" "$total" "$label"
            else
                printf '\e[2m%d updating, %d of %d opened in %s · %ss · Ctrl-C to stop\e[0m' \
                    "$busy" "$opened" "$total" "$label" "$(( EPOCHSECONDS - start ))"
            fi
        }

        render() {
            local final=$1 i
            if (( tty )); then
                (( drawn )) && printf '\e[%dA' "$(( total + 1 ))"
                for i in "${!repos[@]}"; do printf '\r\e[2K'; line_for "$i"; printf '\n'; done
                printf '\r\e[2K'; footer "$final"; printf '\n'
                drawn=1
            else
                # Not a terminal: print each repo once, as its window opens or it's skipped.
                for i in "${!repos[@]}"; do
                    if [[ -z ${printed[i]} && ( ${state[i]} == opened || ${state[i]} == skipped ) ]]; then
                        line_for "$i"; printf '\n'; printed[i]=1
                    fi
                done
                (( final )) && { footer 1; printf '\n'; }
            fi
        }

        (( tty )) && { printf '\e[?25l'; [[ -n $COLUMNS ]] || COLUMNS=$(tput cols 2>/dev/null || echo 100); }
        echo "Updating ${total} repo(s) in parallel, opening them in $label in list order:"

        while :; do
            # Open windows strictly in list order: repo i opens only after its update
            # finished and the window before it is up.
            if [[ $phase == idle ]] && (( next < total )) && [[ -f $tmp/$next.done ]]; then
                if [[ ! -d $root/${repos[next]} ]]; then
                    state[next]=skipped; (( next++ ))
                    continue
                elif (( EPOCHSECONDS - last_open >= delay )); then
                    # Only the first launch of a run can be a cold start.
                    cold=0
                    (( launched )) || pgrep -u "$UID" -x "$editor" &>/dev/null || cold=1
                    launched=1
                    touch "$tmp/launch-marker"
                    setsid "$editor" -n "$root/${repos[next]}" </dev/null &>/dev/null &
                    launch_pid=$! launch_t=$EPOCHSECONDS phase=waiting state[next]=opening
                fi
            elif [[ $phase == waiting ]]; then
                ready=0
                if (( cold )); then
                    # A cold editor takes a while to start; later windows must wait for its
                    # IPC socket or they can overtake the first one.
                    if [[ -n $XDG_RUNTIME_DIR ]]; then
                        [[ -n $(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name 'vscode-*-main.sock' -newer "$tmp/launch-marker" 2>/dev/null) ]] && ready=1
                        (( EPOCHSECONDS - launch_t >= 30 )) && ready=1
                    else
                        (( EPOCHSECONDS - launch_t >= 8 )) && ready=1
                    fi
                else
                    # Editor already running: the launcher hands the folder over and exits.
                    kill -0 "$launch_pid" 2>/dev/null || ready=1
                    (( EPOCHSECONDS - launch_t >= 10 )) && ready=1
                fi
                if (( ready )); then
                    state[next]=opened last_open=$EPOCHSECONDS phase=idle
                    (( next++ ))
                fi
            fi

            (( next >= total )) && [[ $phase == idle ]] && break
            render 0
            (( frame = (frame + 1) % ${#spin[@]} ))
            sleep 0.1
        done
        render 1
    )
}
