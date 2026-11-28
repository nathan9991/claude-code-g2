import { expect, test } from 'bun:test'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

test('HELLO_G2.md contains exactly the hello line', () => {
  const doc = readFileSync(join(import.meta.dir, '../../docs/HELLO_G2.md'), 'utf8')
  expect(doc).toBe('hello from the glasses pipeline\n')
})
