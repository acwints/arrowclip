import type { Recording } from './api'

/** The thumbnail addresses the browser has loaded, by recording. */
export type LoadedPosters = Map<string, { url: string; signedAt: number }>

// The API signs addresses for 10 minutes. The last minute is left for a slow load.
const reuseFor = 9 * 60_000
const storedFile = (url: string | null | undefined) => url?.split('?', 1)[0]

/** Every list signs new addresses, which the browser has not cached. Forgets the loaded ones that must not be used again. */
export function dropStalePosters(loaded: LoadedPosters, recordings: Pick<Recording, 'id' | 'poster_url'>[], now: number) {
  const listed = new Map(recordings.map(recording => [recording.id, storedFile(recording.poster_url)]))
  for (const [id, { url, signedAt }] of loaded) {
    const age = now - signedAt
    if (listed.get(id) !== storedFile(url) || age < 0 || age >= reuseFor) loaded.delete(id)
  }
}
