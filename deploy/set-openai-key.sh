#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
env_file=${CCG2_ENV_FILE:-$(dirname "$script_dir")/backend/.env}
key=
if [ "$#" -gt 0 ]; then
    key=$1
else
    IFS= read -r key || :
fi
key=$(CCG2_KEY="$key" awk 'BEGIN {
    key = ENVIRON["CCG2_KEY"]
    sub(/^[[:space:]]+/, "", key)
    sub(/[[:space:]]+$/, "", key)
    printf "%s", key
}')
case "$key" in
    ''|PASTE_KEY_HERE)
        printf 'ERROR: provide a nonempty OpenAI key, not the placeholder\n' >&2
        exit 1 ;;
    *'
'*)
        printf 'ERROR: the OpenAI key must be a single line\n' >&2
        exit 1 ;;
esac

umask 077
temp_file=
cleanup() {
    if [ -n "$temp_file" ]; then rm -f "$temp_file"; fi
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
temp_file=$(mktemp "$(dirname "$env_file")/.ccg2-env.XXXXXX")
input=/dev/null
if [ -e "$env_file" ]; then input=$env_file; fi
# Preserve even an unterminated final line when replacing an existing key.
final_newline=true
if [ -s "$input" ] && [ -n "$(tail -c 1 "$input")" ]; then final_newline=false; fi
CCG2_KEY="$key" CCG2_ENV_NEWLINE="$final_newline" awk '
    {
        if (NR > 1) printf "%s\n", line
        line = $0
        if ($0 ~ /^OPENAI_API_KEY=/) {
            line = "OPENAI_API_KEY=" ENVIRON["CCG2_KEY"]
            found = 1
        }
    }
    END {
        if (NR) printf "%s", line
        if (!found) {
            if (NR) printf "\n"
            print "OPENAI_API_KEY=" ENVIRON["CCG2_KEY"]
        } else if (ENVIRON["CCG2_ENV_NEWLINE"] == "true") printf "\n"
    }
' "$input" > "$temp_file"
chmod 600 "$temp_file"
mv "$temp_file" "$env_file"
temp_file=

printf 'OPENAI_API_KEY updated in %s\n' "$env_file"
if ! launchctl kickstart -k "gui/$(id -u)/com.liam.ccg2.backend" >/dev/null 2>&1; then
    printf 'WARNING: backend service not loaded - run deploy/install.sh\n' >&2
fi
