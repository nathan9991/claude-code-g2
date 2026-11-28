import { expect, test } from 'bun:test'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import type { RuntimeConfig } from '../config.ts'
import { SseHub } from '../events.ts'
import { buildClaudeArgs, DEFAULT_ALLOWED_TOOLS, HUD_SYSTEM_PROMPT } from './claudeProc.ts'
import { SessionManager } from './manager.ts'

const spawnOptions = { sessionId: 's1', cwd: '/tmp/p', claudeBinary: 'claude' }

test('defaults match upstream argv', () => {
  expect(buildClaudeArgs({ sessionId: 's1', cwd: '/tmp/p', claudeBinary: 'claude' })).toEqual([
    '-p',
    '--input-format', 'stream-json',
    '--output-format', 'stream-json',
    '--verbose',
    '--model', 'sonnet',
    '--add-dir', '/tmp/p',
    '--dangerously-skip-permissions',
    '--allowedTools', 'Bash Read Write Edit Glob Grep WebSearch WebFetch',
    '--append-system-prompt', HUD_SYSTEM_PROMPT,
    '--max-turns', '30',
    '--session-id', 's1',
  ])
  expect(buildClaudeArgs({ ...spawnOptions, resume: true }).slice(-2)).toEqual(['--resume', 's1'])
  expect(DEFAULT_ALLOWED_TOOLS.join(' ')).toBe('Bash Read Write Edit Glob Grep WebSearch WebFetch')

  for (const permissionMode of ['acceptEdits', 'default'] as const) {
    const args = buildClaudeArgs({ ...spawnOptions, model: 'opus', permissionMode })
    expect(args[args.indexOf('--model') + 1]).toBe('opus')
    expect(args).not.toContain('--dangerously-skip-permissions')
    expect(args).toContain('--permission-mode')
    expect(args[args.indexOf('--permission-mode') + 1]).toBe(permissionMode)
  }
})

test('allowedTools null omits the flag', () => {
  const args = buildClaudeArgs({ ...spawnOptions, allowedTools: null })
  expect(args).not.toContain('--allowedTools')
  expect(args).not.toContain('Bash Read Write Edit Glob Grep WebSearch WebFetch')
  expect(args).toEqual(buildClaudeArgs(spawnOptions).filter((arg) =>
    arg !== '--allowedTools' && arg !== 'Bash Read Write Edit Glob Grep WebSearch WebFetch',
  ))
})

test('allowedTools custom list passes through', () => {
  const args = buildClaudeArgs({ ...spawnOptions, allowedTools: ['Read', 'Task'] })
  expect(args).toContain('--allowedTools')
  expect(args[args.indexOf('--allowedTools') + 1]).toBe('Read Task')
})

test('maxTurns 200 yields --max-turns 200', () => {
  const args = buildClaudeArgs({ ...spawnOptions, maxTurns: 200 })
  expect(args).toContain('--max-turns')
  expect(args[args.indexOf('--max-turns') + 1]).toBe('200')
})

test('systemPromptAppend replaces the HUD prompt', () => {
  for (const prompt of ['custom prompt', '']) {
    const args = buildClaudeArgs({ ...spawnOptions, systemPromptAppend: prompt })
    expect(args).toContain('--append-system-prompt')
    expect(args[args.indexOf('--append-system-prompt') + 1]).toBe(prompt)
    expect(args).not.toContain(HUD_SYSTEM_PROMPT)
  }
})

test('SessionManager threads config into the spawned claude argv', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cc-g2-claude-'))
  const claudeBinary = path.join(dir, 'claude-stub')
  const argvPath = path.join(dir, 'argv')
  const sseHub = new SseHub()
  const cfg: RuntimeConfig = {
    token: 'test-token-at-least-16-characters',
    projects: [{ name: 'test', path: dir }],
    defaultProjectName: 'test',
    claudeBinary,
    permissionMode: 'bypassPermissions',
    model: 'sonnet',
    configPath: path.join(dir, 'config.json'),
    configDir: dir,
    sessionsPath: path.join(dir, 'sessions.json'),
    allowedTools: null,
    maxTurns: 200,
    systemPromptAppend: 'custom prompt',
  }
  const manager = new SessionManager(cfg, sseHub)
  try {
    fs.writeFileSync(claudeBinary, `#!/bin/sh
DIR=$(dirname "$0")
printf '%s\\0' "$@" > "$DIR/argv"
cat >/dev/null
printf '%s\\n' '{"type":"result","subtype":"success","is_error":false}'
`, { mode: 0o700 })
    const session = manager.create({ projectName: 'test', firstPrompt: 'hi' })
    const deadline = Date.now() + 5000
    // Wait for the result too, so cleanup happens after the stub consumes stdin.
    const hasResult = () => manager.get(session.id)?.transcript.some((ev) =>
      ev.kind === 'result' && ev.subtype === 'success' && !ev.isError,
    )
    while ((!fs.existsSync(argvPath) || !hasResult()) && Date.now() < deadline) {
      await Bun.sleep(10)
    }
    expect(fs.existsSync(argvPath)).toBe(true)
    expect(hasResult()).toBe(true)
    const args = fs.readFileSync(argvPath, 'utf8').split('\0')
    expect(args.pop()).toBe('')
    expect(args).not.toContain('--allowedTools')
    expect(args).toContain('--max-turns')
    expect(args[args.indexOf('--max-turns') + 1]).toBe('200')
    expect(args).toContain('--append-system-prompt')
    expect(args[args.indexOf('--append-system-prompt') + 1]).toBe('custom prompt')
  } finally {
    manager.shutdown()
    sseHub.close()
    // shutdown saves immediately, but the store still has a pending 500ms save.
    await Bun.sleep(550)
    fs.rmSync(dir, { recursive: true, force: true })
  }
}, 10_000)
