import { afterEach, beforeEach, expect, spyOn, test } from 'bun:test'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import { loadConfig, saveSettings, type ConfigFile } from './config.ts'
import { buildClaudeArgs } from './sessions/claudeProc.ts'

let configDir: string
let configPath: string
let fixture: ConfigFile
let restoreBanner: () => void

beforeEach(() => {
  configDir = fs.mkdtempSync(path.join(os.tmpdir(), 'cc-g2-config-'))
  configPath = path.join(configDir, 'config.json')
  fixture = {
    token: 'test-token-at-least-16-characters',
    projects: [{ name: 'test', path: configDir }],
    defaultProjectName: 'test',
    claudeBinary: 'claude',
    permissionMode: 'bypassPermissions',
    model: 'sonnet',
  }
  const banner = spyOn(console, 'error').mockImplementation(() => {})
  restoreBanner = () => banner.mockRestore()
})

afterEach(() => {
  restoreBanner()
  fs.rmSync(configDir, { recursive: true, force: true })
})

function writeConfig(fields: Record<string, unknown> = {}): void {
  fs.writeFileSync(configPath, JSON.stringify({ ...fixture, ...fields }, null, 2) + '\n')
}

test('config.json with the new fields parses', () => {
  writeConfig({ allowedTools: ['Read', 'Task'], maxTurns: 200, systemPromptAppend: 'x' })
  const rt = loadConfig(configDir)
  expect(rt.allowedTools).toEqual(['Read', 'Task'])
  expect(rt.maxTurns).toBe(200)
  expect(rt.systemPromptAppend).toBe('x')

  writeConfig({ allowedTools: null })
  const unrestricted = loadConfig(configDir)
  expect(unrestricted.allowedTools).toBeNull()
  expect('allowedTools' in unrestricted).toBe(true)

  writeConfig({ systemPromptAppend: '' })
  const emptyPrompt = loadConfig(configDir)
  expect(emptyPrompt.systemPromptAppend).toBe('')
  expect('systemPromptAppend' in emptyPrompt).toBe(true)
})

test('config.json without them yields identical RuntimeConfig defaults as before', () => {
  writeConfig()
  const before = fs.readFileSync(configPath)
  const rt = loadConfig(configDir)
  expect(rt).toStrictEqual({
    ...fixture,
    configPath,
    configDir,
    sessionsPath: path.join(configDir, 'sessions.json'),
  })
  for (const field of ['allowedTools', 'maxTurns', 'systemPromptAppend']) {
    expect(field in rt).toBe(false)
  }
  expect(fs.readFileSync(configPath)).toEqual(before)
})

test('maxTurns 0 / -5 / 1.5 / \'x\' fall back to 30 at config load with a warning', () => {
  const warn = spyOn(console, 'warn').mockImplementation(() => {})
  try {
    for (const maxTurns of [0, -5, 1.5, 'x', null]) {
      warn.mockClear()
      writeConfig({ maxTurns })
      const before = fs.readFileSync(configPath)
      const rt = loadConfig(configDir)
      expect(warn.mock.calls.some(([message]) =>
        typeof message === 'string' &&
        message.includes('[config]') && message.includes('maxTurns') && message.includes('default'),
      )).toBe(true)
      expect('maxTurns' in rt).toBe(false)
      const args = buildClaudeArgs({
        sessionId: 's',
        cwd: '/tmp',
        claudeBinary: 'claude',
        maxTurns: rt.maxTurns,
      })
      expect(args).toContain('--max-turns')
      expect(args[args.indexOf('--max-turns') + 1]).toBe('30')
      expect(fs.readFileSync(configPath)).toEqual(before)
    }
  } finally {
    warn.mockRestore()
  }
})

test('invalid allowedTools and systemPromptAppend fall back with a warning', () => {
  const invalidFields: [string, unknown][] = [
    ['allowedTools', 'Bash'],
    ['allowedTools', [1, 2]],
    ['allowedTools', []],
    ['allowedTools', ['Read', '']],
    ['systemPromptAppend', 123],
    ['systemPromptAppend', null],
  ]
  const warn = spyOn(console, 'warn').mockImplementation(() => {})
  try {
    for (const [field, value] of invalidFields) {
      warn.mockClear()
      writeConfig({ [field]: value })
      const before = fs.readFileSync(configPath)
      const rt = loadConfig(configDir)
      expect(warn.mock.calls.some(([message]) =>
        typeof message === 'string' &&
        message.includes('[config]') && message.includes(field) && message.includes('default'),
      )).toBe(true)
      expect(field in rt).toBe(false)
      expect(fs.readFileSync(configPath)).toEqual(before)
    }
  } finally {
    warn.mockRestore()
  }
})

test('saveSettings preserves spawn fields', () => {
  writeConfig({ allowedTools: null, maxTurns: 200, systemPromptAppend: 'x' })
  const rt = loadConfig(configDir)
  saveSettings(rt, { model: 'opus' })
  const onDisk = JSON.parse(fs.readFileSync(configPath, 'utf8'))
  expect(onDisk.model).toBe('opus')
  expect(onDisk.allowedTools).toBeNull()
  expect(onDisk.maxTurns).toBe(200)
  expect(onDisk.systemPromptAppend).toBe('x')

  writeConfig()
  const legacy = loadConfig(configDir)
  const next = saveSettings(legacy, { model: 'opus' })
  const legacyOnDisk = JSON.parse(fs.readFileSync(configPath, 'utf8'))
  expect(legacyOnDisk.model).toBe('opus')
  for (const field of ['allowedTools', 'maxTurns', 'systemPromptAppend']) {
    expect(field in legacyOnDisk).toBe(false)
    expect(field in next).toBe(false)
  }
})
