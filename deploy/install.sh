#!/bin/sh
set -eu

PATH=$PATH:$HOME/.local/bin:/opt/homebrew/bin:$HOME/.bun/bin
export PATH

dry_run=false
for arg do
    case "$arg" in
        --dry-run) dry_run=true ;;
        *) printf 'Usage: %s [--dry-run]\n' "$0" >&2; exit 2 ;;
    esac
done

if ! "$dry_run" && [ -z "$(command -v bun)" ]; then
    printf 'ERROR: bun was not found on PATH; install Bun before running deploy/install.sh\n' >&2
    exit 1
fi

script_dir=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
root=${CCG2_ROOT:-$(dirname "$script_dir")}
agents_dir=$HOME/Library/LaunchAgents
logs_dir=$HOME/Library/Logs/ccg2
uid=$(id -u)
temp_dir=
temp_file=

action() {
    if "$dry_run"; then printf '[dry-run] '; fi
    printf '%s\n' "$*"
}

cleanup() {
    if [ -n "$temp_file" ]; then rm -f "$temp_file"; fi
    if [ -n "$temp_dir" ]; then
        action 'Remove temporary template validation directory'
        rm -rf "$temp_dir"
    fi
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

for component in backend frontend; do
    action "cd \"$root/$component\" && bun install"
    if ! "$dry_run"; then (cd "$root/$component" && bun install); fi
done
action "cd \"$root/frontend\" && bun x vite build"
if ! "$dry_run"; then (cd "$root/frontend" && bun x vite build); fi

env_file=$root/backend/.env
if [ -e "$env_file" ] || [ -L "$env_file" ]; then
    action "Existing \"$env_file\" left untouched"
else
    action "Seed \"$env_file\" with the placeholder OpenAI key; chmod 600"
    if ! "$dry_run"; then
        (umask 077; set -C; printf '%s\n' \
            '# drop your OpenAI key with: deploy/set-openai-key.sh sk-...' \
            'OPENAI_API_KEY=PASTE_KEY_HERE' > "$env_file")
        chmod 600 "$env_file"
    fi
fi

action "mkdir -p \"$logs_dir\" \"$agents_dir\""
if "$dry_run"; then
    action 'Create temporary directory for template validation'
    temp_dir=$(mktemp -d "${TMPDIR:-/tmp}/ccg2-install.XXXXXX")
else
    mkdir -p "$logs_dir" "$agents_dir"
fi

# Escape XML text first, then sed's replacement syntax (including its delimiter).
escaped_home=$(printf '%s\n' "$HOME" | sed \
    -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' \
    -e 's/[\\&|]/\\&/g')
for component in backend frontend; do
    label=com.liam.ccg2.$component
    destination=$agents_dir/$label.plist
    action "Render $label.plist.tmpl to \"$destination\" via temporary file and mv"
    if "$dry_run"; then
        rendered=$temp_dir/$label.plist
    else
        temp_file=$(mktemp "$agents_dir/.$label.XXXXXX")
        rendered=$temp_file
    fi
    sed "s|__HOME__|$escaped_home|g" "$script_dir/$label.plist.tmpl" > "$rendered"
    action "Verify no __HOME__ placeholders remain in \"$destination\""
    if grep -q '__HOME__' "$rendered"; then
        printf 'ERROR: unresolved __HOME__ placeholder in %s\n' "$label" >&2
        exit 1
    fi
    if command -v plutil >/dev/null 2>&1; then
        action "plutil -lint \"$destination\" (validate rendered temporary file)"
        if ! plutil -lint "$rendered" >/dev/null 2>&1; then
            printf 'ERROR: plist validation failed for %s\n' "$destination" >&2
            exit 1
        fi
    fi
    if ! "$dry_run"; then
        action "mv rendered plist to \"$destination\""
        mv "$rendered" "$destination"
        temp_file=
    fi
done

for component in backend frontend; do
    label=com.liam.ccg2.$component
    destination=$agents_dir/$label.plist
    service=gui/$uid/$label
    action "launchctl bootout $service 2>/dev/null || true"
    if ! "$dry_run"; then launchctl bootout "$service" 2>/dev/null || true; fi
    attempt=1
    while :; do
        action "launchctl bootstrap gui/$uid \"$destination\" (attempt $attempt/5; sleep 1 between failures)"
        if "$dry_run" || launchctl bootstrap "gui/$uid" "$destination"; then break; fi
        if [ "$attempt" -ge 5 ]; then
            printf 'ERROR: could not bootstrap %s after 5 attempts\n' "$label" >&2
            exit 1
        fi
        action 'sleep 1 before retrying bootstrap'
        sleep 1
        attempt=$((attempt + 1))
    done
    action "launchctl kickstart -k $service"
    if ! "$dry_run"; then launchctl kickstart -k "$service"; fi
done

if "$dry_run"; then
    cleanup
    temp_dir=
fi

action "Logs: $logs_dir"
action 'Setup URL: http://<tailscale-ip>:5173/?backend=http%3A%2F%2F<tailscale-ip>%3A8787&token=<token>'
