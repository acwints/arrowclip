import assert from 'node:assert/strict'
import { dropStalePosters } from '../src/posters.ts'

const minute = 60_000
const start = Date.UTC(2026, 0, 1)
const address = (id, signature, name = 'poster') => `https://bucket.test/w/${id}/${name}?X-Amz-Signature=${signature}`
const row = (id, signature, name) => ({ id, poster_url: address(id, signature, name) })

function kept(rows, now) {
  const loaded = new Map([['a', { url: address('a', 1), signedAt: start }]])
  dropStalePosters(loaded, rows, now)
  return loaded.get('a')?.url
}

assert.equal(kept([row('a', 2), row('b', 2)], start + minute), address('a', 1), 'Reuse a loaded address')
assert.equal(kept([row('a', 2)], start + 9 * minute - 1), address('a', 1), 'Reuse until the margin')
assert.equal(kept([row('a', 2)], start + 9 * minute), undefined, 'Stop a minute before the address expires')
assert.equal(kept([row('a', 2)], start - 1), undefined, 'Stop when the clock was set back')
assert.equal(kept([row('a', 2, 'poster-2')], start + minute), undefined, 'Use a replaced thumbnail')
assert.equal(kept([{ id: 'a', poster_url: null }], start + minute), undefined, 'Forget a removed thumbnail')
assert.equal(kept([row('b', 2)], start + minute), undefined, 'Forget a deleted recording')
assert.equal(kept([], start + minute), undefined, 'Forget everything with an empty list')
console.log('Thumbnail address checks passed.')
