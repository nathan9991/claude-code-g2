#!/bin/sh
set -eu

deploy_dir=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
# Capture Bun before installing the stubs. Only this absolute path may run Bun.
real_bun=$(command -v bun)
case "$real_bun" in /*) ;; *) real_bun=$(pwd)/$real_bun ;; esac
umask 077
work=$(mktemp -d "${TMPDIR:-/tmp}/ccg2-tests.XXXXXX")
server_pid=
cleanup() {
    if [ -n "$server_pid" ]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    rm -rf "$work"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

HOME=$work/home
TMPDIR=$work/tmp
# Keep real bunx off PATH so accidental calls fail instead of running a build.
PATH=$work/bin:/usr/bin:/bin:/usr/sbin:/sbin
CCG2_STUB_LOG=$work/commands.log
CCG2_BOOTSTRAP_COUNT=$work/bootstrap-count
CCG2_BOOTSTRAP_FAILURES=0
CCG2_LAUNCHCTL_EXIT=0
export HOME TMPDIR PATH CCG2_STUB_LOG CCG2_BOOTSTRAP_COUNT
export CCG2_BOOTSTRAP_FAILURES CCG2_LAUNCHCTL_EXIT
mkdir -p "$HOME" "$TMPDIR" "$work/bin" "$work/repo/backend" "$work/repo/frontend"
: > "$CCG2_STUB_LOG"
cat > "$work/bin/stub" <<'STUB'
#!/bin/sh
set -eu
name=${0##*/}
{
    printf '%s' "$name"
    for arg do printf ' %s' "$arg"; done
    printf '\n'
} >> "$CCG2_STUB_LOG"
if [ "$name" = bun ]; then
    is_pack=false
    output=
    previous=
    for arg do
        if [ "$arg" = pack ]; then is_pack=true; fi
        if [ "$previous" = -o ]; then output=$arg; fi
        previous=$arg
    done
    if "$is_pack"; then
        case "${CCG2_PACK_EMIT-}" in
            ehpk) printf 'EHPKfixture\n' > "$output" ;;
            junk) printf 'not a package\n' > "$output" ;;
        esac
    fi
fi
if [ "$name" = launchctl ]; then
    case "${1-}" in
        bootout) exit 1 ;;
        bootstrap)
            count=0
            if [ -f "$CCG2_BOOTSTRAP_COUNT" ]; then count=$(cat "$CCG2_BOOTSTRAP_COUNT"); fi
            count=$((count + 1))
            printf '%s\n' "$count" > "$CCG2_BOOTSTRAP_COUNT"
            if [ "$count" -le "$CCG2_BOOTSTRAP_FAILURES" ]; then exit 1; fi ;;
    esac
    exit "$CCG2_LAUNCHCTL_EXIT"
fi
STUB
chmod +x "$work/bin/stub"
for name in bun launchctl; do ln -s stub "$work/bin/$name"; done
# Running from here also checks that the scripts do not depend on the caller's cwd.
cd "$work"
passes=0
failures=0
check() {
    description=$1
    shift
    if "$@"; then
        printf 'PASS: %s\n' "$description"
        passes=$((passes + 1))
    else
        printf 'FAIL: %s\n' "$description"
        failures=$((failures + 1))
    fi
}
status_is() {
    expected_status=$1
    shift
    actual_status=0
    "$@" || actual_status=$?
    [ "$actual_status" -eq "$expected_status" ]
}
absent() { ! grep -Fq -- "$1" "$2"; }
mode_600() { [ "$(stat -f '%Lp' "$1")" = 600 ]; }
empty_dir() { [ -z "$(ls -A "$1")" ]; }
all_dry_run() { ! grep -v '^\[dry-run\] ' "$1"; }
install() { CCG2_ROOT="$work/repo" "$deploy_dir/install.sh" "$@" > "$install_output" 2>&1; }
set_key() { "$deploy_dir/set-openai-key.sh" "$@" > "$work/key.out" 2> "$work/key.err"; }
key_hidden() {
    absent "$1" "$work/key.out" && absent "$1" "$work/key.err" &&
        absent 'sk-' "$work/key.out" && absent 'sk-' "$work/key.err"
}

# Dry runs must be deterministic and leave both the repo and fake HOME alone.
printf '%s\n' 'OPENAI_API_KEY=sk-existing' > "$work/repo/backend/.env"
before=$(cksum < "$work/repo/backend/.env")
install_output=$work/dry-one.out
check 'first dry run succeeds' install --dry-run
install_output=$work/dry-two.out
check 'second dry run succeeds' install --dry-run
check 'dry-run output is byte-identical' cmp -s "$work/dry-one.out" "$work/dry-two.out"
check 'dry run preserves .env checksum' test "$before" = "$(cksum < "$work/repo/backend/.env")"
for component in backend frontend; do
    check "dry run names $component destination" grep -Fq "$HOME/Library/LaunchAgents/com.liam.ccg2.$component.plist" "$install_output"
done
check 'dry run includes bootstrap' grep -Fq 'launchctl bootstrap' "$install_output"
check 'dry run includes bun install' grep -Fq 'bun install' "$install_output"
check 'dry run includes bun x vite build' grep -Fq 'bun x vite build' "$install_output"
check 'dry run reports existing .env untouched' grep -Fq 'left untouched' "$install_output"
check 'every dry-run action is prefixed' all_dry_run "$install_output"
check 'dry run invokes no stubbed commands' test ! -s "$CCG2_STUB_LOG"
check 'dry run creates no Library directory' test ! -e "$HOME/Library"
check 'dry run removes its temporary directory' empty_dir "$TMPDIR"
check 'unknown flags exit 2' status_is 2 install --unknown
rm "$work/repo/backend/.env"
check 'dry run with missing .env succeeds' install --dry-run
check 'dry run reports that it would seed .env' grep -Fq 'Seed ' "$install_output"
check 'dry run does not seed .env' test ! -e "$work/repo/backend/.env"

# Real installation, with all build and launchd operations stubbed.
install_output=$work/install.out
check 'installation succeeds even when bootout fails' install
printf '%s\n' '# drop your OpenAI key with: deploy/set-openai-key.sh sk-...' \
    'OPENAI_API_KEY=PASTE_KEY_HERE' > "$work/expected.env"
check 'seed .env contains exactly the two required lines' cmp -s "$work/expected.env" "$work/repo/backend/.env"
check 'seed .env mode is 600' mode_600 "$work/repo/backend/.env"
for component in backend frontend; do
    plist=$HOME/Library/LaunchAgents/com.liam.ccg2.$component.plist
    check "$component plist exists" test -f "$plist"
    check "$component plist has no placeholders" absent '__HOME__' "$plist"
    check "$component plist includes local CLI PATH" grep -Fq "$HOME/.local/bin" "$plist"
    check "$component plist passes plutil" plutil -lint "$plist"
done
check 'log directory exists' test -d "$HOME/Library/Logs/ccg2"
uid=$(id -u)
{
    printf '%s\n' 'bun install' 'bun install' 'bun x vite build'
    for component in backend frontend; do
        printf '%s\n' "launchctl bootout gui/$uid/com.liam.ccg2.$component" \
            "launchctl bootstrap gui/$uid $HOME/Library/LaunchAgents/com.liam.ccg2.$component.plist" \
            "launchctl kickstart -k gui/$uid/com.liam.ccg2.$component"
    done
} > "$work/expected-commands"
check 'builds and service commands have exact arguments and order' cmp -s "$work/expected-commands" "$CCG2_STUB_LOG"
printf '%s\n' 'OPENAI_API_KEY=sk-real' > "$work/repo/backend/.env"
chmod 640 "$work/repo/backend/.env"
before=$(cksum < "$work/repo/backend/.env")
check 'reinstallation succeeds' install
check 'reinstallation preserves existing .env bytes' test "$before" = "$(cksum < "$work/repo/backend/.env")"
check 'reinstallation preserves existing .env permissions' test "$(stat -f '%Lp' "$work/repo/backend/.env")" = 640
check 'reinstallation reports .env untouched' grep -Fq 'left untouched' "$install_output"

# Special HOME characters must survive both sed substitution and XML decoding.
ordinary_home=$HOME
HOME="$work/home with & pipes| and <xml>"
export HOME
check 'dry run accepts HOME containing spaces, ampersand, pipe and XML characters' install --dry-run
check 'special HOME dry run creates no Library' test ! -e "$HOME/Library"
check 'installation accepts special HOME' install
for component in backend frontend; do
    plist=$HOME/Library/LaunchAgents/com.liam.ccg2.$component.plist
    check "$component special HOME plist is valid" plutil -lint "$plist"
    check "$component HOME is preserved after XML decoding" test "$(plutil -extract EnvironmentVariables.HOME raw -o - "$plist")" = "$HOME"
done
HOME=$ordinary_home
export HOME

# Bootstrap retries are bounded and never kickstart a service that failed to load.
: > "$CCG2_STUB_LOG"
rm -f "$CCG2_BOOTSTRAP_COUNT"
CCG2_BOOTSTRAP_FAILURES=2
check 'bootstrap succeeds after transient failures' install
check 'backend bootstrap retried twice' test "$(grep -c 'launchctl bootstrap .*com.liam.ccg2.backend.plist' "$CCG2_STUB_LOG")" -eq 3
: > "$CCG2_STUB_LOG"
rm -f "$CCG2_BOOTSTRAP_COUNT"
CCG2_BOOTSTRAP_FAILURES=10
check 'bootstrap exhaustion exits 1' status_is 1 install
check 'bootstrap stops after five attempts' test "$(grep -c 'launchctl bootstrap' "$CCG2_STUB_LOG")" -eq 5
check 'failed bootstrap does not kickstart' absent 'kickstart' "$CCG2_STUB_LOG"
CCG2_BOOTSTRAP_FAILURES=0

# Key replacement, append, creation, validation, and nonfatal restart failure.
CCG2_ENV_FILE=$work/key.env
export CCG2_ENV_FILE
printf '%s\n' '# keep this comment' 'OPENAI_API_KEY=PASTE_KEY_HERE' 'PORT=8787' > "$CCG2_ENV_FILE"
key='sk-argument&literal\value|test'
padded_key=$(printf ' \t%s\r ' "$key")
: > "$CCG2_STUB_LOG"
check 'key argument with surrounding whitespace and CR succeeds' set_key "$padded_key"
printf '%s\n' '# keep this comment' "OPENAI_API_KEY=$key" 'PORT=8787' > "$work/expected.env"
check 'key replaces placeholder and preserves other lines in order' cmp -s "$work/expected.env" "$CCG2_ENV_FILE"
check 'updated key file mode is 600' mode_600 "$CCG2_ENV_FILE"
check 'argument key and prefix never appear in output' key_hidden "$key"
printf '%s\n' "launchctl kickstart -k gui/$uid/com.liam.ccg2.backend" > "$work/expected-commands"
check 'key update kickstarts the backend with exact arguments' cmp -s "$work/expected-commands" "$CCG2_STUB_LOG"
printf '%s' '  sk-stdin  ' > "$work/key.input"
check 'key from stdin without a final newline succeeds' set_key < "$work/key.input"
check 'stdin key is trimmed and written' grep -Fxq 'OPENAI_API_KEY=sk-stdin' "$CCG2_ENV_FILE"
check 'stdin key never appears in output' key_hidden 'sk-stdin'
cp "$CCG2_ENV_FILE" "$work/key.before"
check 'empty argument exits 1' status_is 1 set_key '' < /dev/null
check 'empty argument leaves file unchanged' cmp -s "$work/key.before" "$CCG2_ENV_FILE"
check 'empty stdin exits 1' status_is 1 set_key < /dev/null
check 'empty stdin leaves file unchanged' cmp -s "$work/key.before" "$CCG2_ENV_FILE"
check 'placeholder exits 1' status_is 1 set_key PASTE_KEY_HERE
check 'placeholder leaves file unchanged' cmp -s "$work/key.before" "$CCG2_ENV_FILE"
printf '# keep this comment\nOPENAI_API_KEY=old\nPORT=8787' > "$CCG2_ENV_FILE"
check 'replacement accepts an unterminated final line' set_key sk-no-final-newline
printf '# keep this comment\nOPENAI_API_KEY=sk-no-final-newline\nPORT=8787' > "$work/expected.env"
check 'replacement preserves other lines byte for byte without a final newline' cmp -s "$work/expected.env" "$CCG2_ENV_FILE"
printf '%s\n' '# keep this comment' 'PORT=8787' > "$CCG2_ENV_FILE"
check 'key appends when absent' set_key sk-appended
printf '%s\n' '# keep this comment' 'PORT=8787' 'OPENAI_API_KEY=sk-appended' > "$work/expected.env"
check 'appended key preserves preceding lines' cmp -s "$work/expected.env" "$CCG2_ENV_FILE"
rm "$CCG2_ENV_FILE"
check 'key creates a missing file' set_key sk-created
printf '%s\n' 'OPENAI_API_KEY=sk-created' > "$work/expected.env"
check 'created key file has correct contents' cmp -s "$work/expected.env" "$CCG2_ENV_FILE"
check 'created key file mode is 600' mode_600 "$CCG2_ENV_FILE"
CCG2_LAUNCHCTL_EXIT=1
check 'restart failure still exits 0' set_key sk-restart-failure
check 'restart failure prints the required warning' grep -Fq 'WARNING: backend service not loaded - run deploy/install.sh' "$work/key.err"
check 'restart failure does not leak the key' key_hidden 'sk-restart-failure'
CCG2_LAUNCHCTL_EXIT=0

# Package builds use a temporary dist and only copy a validated EHPK to the caller.
sdk_package=$work/repo/frontend/node_modules/@evenrealities/even_hub_sdk/package.json
mkdir -p "$(dirname "$sdk_package")"
printf '{\n  "version": "0.0.9"\n}\n' > "$sdk_package"
pack() { CCG2_ROOT="$work/repo" "$deploy_dir/pack-ehpk.sh" "$@" > "$work/pack.out" 2> "$work/pack.err"; }
ehpk_header() { [ "$(head -c 4 "$1")" = EHPK ]; }
pack_commands() {
    build_dir=$(sed -n '2s|^bun x vite build --base \./ --outDir \(.*\)/dist --emptyOutDir$|\1|p' "$CCG2_STUB_LOG")
    case "$build_dir" in
        "$TMPDIR"/ccg2-pack.??????) ;;
        *) return 1 ;;
    esac
    printf '%s\n' 'bun install' \
        "bun x vite build --base ./ --outDir $build_dir/dist --emptyOutDir" \
        "bun x @evenrealities/evenhub-cli pack app.json $build_dir/dist --sdk-ver 0.0.9 -o $build_dir/claude-code-g2.ehpk" \
        > "$work/expected-commands"
    cmp -s "$work/expected-commands" "$CCG2_STUB_LOG"
}
CCG2_PACK_EMIT=ehpk
export CCG2_PACK_EMIT
: > "$CCG2_STUB_LOG"
package_output=$work/packages/explicit.ehpk
check 'pack succeeds with an explicit output path' pack "$package_output"
check 'pack creates the output file' test -s "$package_output"
check 'package starts with EHPK' ehpk_header "$package_output"
# The script prints the physical path (e.g. /var/folders resolves to /private/var/folders).
physical_output=$(CDPATH='' cd -P "$work/packages" && pwd)/explicit.ehpk
check 'pack prints the absolute output path' grep -Fxq "Package: $physical_output" "$work/pack.out"
check 'pack prints the byte size' grep -Fxq "Bytes: $(wc -c < "$package_output" | tr -d '[:space:]')" "$work/pack.out"
check 'pack prints the package sha256' grep -Fxq "$(shasum -a 256 "$physical_output")" "$work/pack.out"
check 'pack commands have exact arguments and order with a shared temporary directory' pack_commands
check 'pack removes its temporary directory' empty_dir "$TMPDIR"
check 'pack resolves a relative path with spaces from the caller cwd' pack 'relative packages/custom.ehpk'
check 'relative package lands in the caller cwd' test -s "$work/relative packages/custom.ehpk"
check 'pack succeeds with the default output path' pack
check 'default package lands in the caller cwd' test -s "$work/claude-code-g2.ehpk"
check 'default package starts with EHPK' ehpk_header "$work/claude-code-g2.ehpk"
check 'successful packs leave no temporary directory' empty_dir "$TMPDIR"
check 'pack never creates frontend/dist' test ! -e "$work/repo/frontend/dist"
for emission in none junk; do
    CCG2_PACK_EMIT=$emission
    package_output=$work/rejected-$emission/package.ehpk
    check "pack emitting $emission exits 1" status_is 1 pack "$package_output"
    check "pack emitting $emission reports ERROR" grep -Fq ERROR "$work/pack.err"
    check "pack emitting $emission names the expected package" grep -Fq '/claude-code-g2.ehpk' "$work/pack.err"
    check "pack emitting $emission does not create the output" test ! -e "$package_output"
    check "pack emitting $emission does not create the output parent" test ! -e "$(dirname "$package_output")"
    check "pack emitting $emission removes its temporary directory" empty_dir "$TMPDIR"
done
CCG2_PACK_EMIT=ehpk
printf '{}\n' > "$sdk_package"
check 'missing SDK version exits 1' status_is 1 pack "$work/missing-version.ehpk"
check 'missing SDK version reports ERROR' grep -Fq ERROR "$work/pack.err"
check 'missing SDK version does not create the output' test ! -e "$work/missing-version.ehpk"
rm "$sdk_package"
check 'missing SDK package.json exits 1' status_is 1 pack "$work/missing-sdk.ehpk"
check 'missing SDK package.json reports ERROR' grep -Fq ERROR "$work/pack.err"
check 'missing SDK package.json does not create the output' test ! -e "$work/missing-sdk.ehpk"
check 'missing SDK removes its temporary directory' empty_dir "$TMPDIR"
: > "$CCG2_STUB_LOG"
check 'pack with two arguments exits 2' status_is 2 pack one two
check 'pack usage is on stderr' grep -Fq 'Usage:' "$work/pack.err"
check 'pack usage invokes no build commands' test ! -s "$CCG2_STUB_LOG"
check 'failed packs never create frontend/dist' test ! -e "$work/repo/frontend/dist"
unset CCG2_PACK_EMIT

# Serve real HTTP using only the captured, absolute Bun executable.
dist=$work/dist
mkdir -p "$dist/assets" "$dist/nested"
marker=CCG2_UNIQUE_INDEX_MARKER
printf '<html>%s</html>\n' "$marker" > "$dist/index.html"
printf '%s\n' 'console.log("fixture");' > "$dist/assets/app.js"
printf '%s\n' 'body { color: green; }' > "$dist/assets/app.css"
printf '%s\n' '<html>NESTED_INDEX_MARKER</html>' > "$dist/nested/index.html"
printf '%s\n' 'OUTSIDE_DIST_SECRET_MARKER' > "$work/tests.sh"
test_frontend() {
    if ! port=$("$real_bun" -e 'const s = Bun.serve({port: 0, hostname: "127.0.0.1", fetch() { return new Response(""); }}); console.log(s.port); s.stop(true);' 2> "$work/port.err"); then
        check 'real Bun can bind a local port for HTTP tests' false
        cat "$work/port.err" >&2
        return
    fi
    PORT=$port DIST_DIR=$dist "$real_bun" "$deploy_dir/serve-frontend.ts" > "$work/server.log" 2>&1 &
    server_pid=$!
    base=http://127.0.0.1:$port
    ready=false
    attempt=0
    while [ "$attempt" -lt 20 ]; do
        if curl --noproxy '*' --silent --fail --max-time 0.2 "$base/" > /dev/null 2>&1; then
            ready=true
            break
        fi
        if ! kill -0 "$server_pid" 2>/dev/null; then break; fi
        sleep 0.2
        attempt=$((attempt + 1))
    done
    check 'frontend becomes ready within 10 seconds' "$ready"
    if ! "$ready"; then
        cat "$work/server.log" >&2
        return
    fi
    get() {
        http_status=$(curl --noproxy '*' --path-as-is --silent --show-error --max-time 2 \
            -D "$work/headers" -o "$work/body" -w '%{http_code}' "$base$1") || return 1
        [ "$http_status" = 200 ]
    }
    for route in / /index.html /nonexistent/route /../tests.sh /%2e%2e/tests.sh /%2Fetc/passwd /bad%escape /bad%00path; do
        check "GET $route returns 200" get "$route"
        check "GET $route returns the SPA index" grep -Fq "$marker" "$work/body"
        check "GET $route does not expose outside contents" absent 'OUTSIDE_DIST_SECRET_MARKER' "$work/body"
        check "GET $route index is not cached" grep -iq '^cache-control: no-cache' "$work/headers"
    done
    check 'JavaScript asset returns 200' get /assets/app.js
    check 'JavaScript MIME type is correct' grep -iq '^content-type: .*javascript' "$work/headers"
    check 'JavaScript bytes are preserved' cmp -s "$dist/assets/app.js" "$work/body"
    check 'CSS asset returns 200' get /assets/app.css
    check 'CSS MIME type is correct' grep -iq '^content-type: text/css' "$work/headers"
    check 'CSS bytes are preserved' cmp -s "$dist/assets/app.css" "$work/body"
    check 'directory index returns 200' get /nested/
    check 'directory serves its index.html' grep -Fq NESTED_INDEX_MARKER "$work/body"
    check 'directory index is not cached' grep -iq '^cache-control: no-cache' "$work/headers"
    check 'startup log names the actual port' grep -Fq "Frontend listening on port $port" "$work/server.log"
    check 'startup log has exactly one line' test "$(wc -l < "$work/server.log" | tr -d ' ')" -eq 1
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
    server_pid=
}
test_frontend

printf '%s passed; %s failed\n' "$passes" "$failures"
[ "$failures" -eq 0 ]
