# Always-on Mac Mini deployment

These launchd agents keep the backend and built frontend running on the Mac Mini,
reached over Tailscale at **100.90.187.73**, with no tunnel. `dev.sh` remains for development.
The services listen on ports 8787 and 5173 and run in the logged-in user's GUI session.

Prerequisites: Bun at `/opt/homebrew/bin/bun`, the Claude CLI at
`~/.local/bin/claude` logged in, Tailscale connected, and the repo at
`~/claude-code-g2`. `install.sh` finds Bun at `/opt/homebrew/bin` or `~/.bun/bin`
even over non-interactive SSH.

```sh
git clone https://github.com/nathan9991/claude-code-g2 ~/claude-code-g2 && cd ~/claude-code-g2 && deploy/install.sh
```

After `git pull`, rerun `deploy/install.sh` to install dependencies, rebuild, and
restart both services. Existing `backend/.env` files remain untouched. Preview with
`deploy/install.sh --dry-run`; it validates the rendered plists without installing
dependencies, creating configuration files, or changing services.

Set the OpenAI key remotely (the helper restarts the backend):

```sh
ssh max@100.90.187.73 '~/claude-code-g2/deploy/set-openai-key.sh sk-...'
printf %s "$KEY" | ssh max@100.90.187.73 '~/claude-code-g2/deploy/set-openai-key.sh'
```

Open this setup URL, substituting the Tailscale IP and backend token:

```text
http://<tailscale-ip>:5173/?backend=http%3A%2F%2F<tailscale-ip>%3A8787&token=<token from ~/.cc-g2/config.json>
```

Read the token on the Mac Mini:

```sh
bun -e 'console.log(require(process.env.HOME+"/.cc-g2/config.json").token)'
```

Logs: `~/Library/Logs/ccg2/{backend,frontend}.log` (each includes stdout and stderr).
Inspect or manage either service by setting `service=backend` or `service=frontend`:

```sh
service=backend
launchctl print "gui/$(id -u)/com.liam.ccg2.$service"
launchctl kickstart -k "gui/$(id -u)/com.liam.ccg2.$service"
launchctl bootout "gui/$(id -u)/com.liam.ccg2.$service"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.liam.ccg2.$service.plist"
```

## Even Hub package (.ehpk)

From the repo root, run:

```sh
deploy/pack-ehpk.sh
deploy/pack-ehpk.sh /tmp/claude-code-g2.ehpk
```

The default output is `./claude-code-g2.ehpk` in the caller's working directory;
relative output paths are also resolved there. The script installs frontend
dependencies, builds with a relative asset base in a temporary directory, and
packages with the installed SDK version. It validates the EHPK header, copies the
package to the output path, and prints its absolute path, byte size, and SHA-256.
It does not write to `frontend/dist`.

`frontend/app.json` uses the evenhub-cli 0.2.0 schema. Its network whitelist must
contain the exact backend origin (scheme, host, and port); edit it and repack if
the backend moves. Credentials persist in Even bridge storage sandboxed per
`package_id`, so enter the backend URL and token once on the packaged app's
Connect screen. QR dev-sideload values do not carry over. Publishing with
`evenhub login`, `create`/`upload` is a manual step.

## Tests

Run `sh deploy/tests.sh` to check dry-run determinism, installation and retry
behavior, plist validity, key updates and privacy, SPA routing, asset MIME types,
caching, traversal protection, and package commands, output validation, caller
paths, and temporary directory cleanup. Tests use a temporary fake home and repo
with stubbed build/service commands; only the frontend fixture server uses real Bun.
`CCG2_ROOT` overrides the installer and packager's repo root, `CCG2_ENV_FILE`
overrides the key helper's target, and `DIST_DIR`/`PORT` override the frontend
server defaults.
