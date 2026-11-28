import { expect, test } from 'bun:test'
import * as fs from 'node:fs'
import * as path from 'node:path'

const helloPath = path.join(import.meta.dir, '../../docs/HELLO_G2.md')

test('hello_g2_doc_exists', () => {
  expect(fs.existsSync(helloPath)).toBe(true)
})

test('hello_g2_doc_has_exact_single_line', () => {
  expect(fs.readFileSync(helloPath, 'utf8')).toBe('hello from the glasses pipeline\n')
})
