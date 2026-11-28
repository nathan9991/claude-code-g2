import { expect, test } from 'bun:test'
import { renderToString } from 'react-dom/server'
import { MemoryRouter } from 'react-router'
import { App } from '../src/App'

for (const pathname of ['/', '/g/anything', '/index.html']) {
  test(`renders the app shell at ${pathname}`, () => {
    const html = renderToString(
      <MemoryRouter initialEntries={[pathname]}>
        <App />
      </MemoryRouter>,
    )
    expect(html).toContain('Claude Code G2')
  })
}
