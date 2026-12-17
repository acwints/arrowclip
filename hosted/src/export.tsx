import { useEffect, useRef, useState } from 'react'
import { downloadZip } from 'client-zip'
import { api, loadRecording, type Recording } from './api'
import { ErrorMessage, useAction } from './ui'

type SavePicker = (options: { suggestedName: string }) => Promise<FileSystemFileHandle>
const save = (window as Window & { showSaveFilePicker?: SavePicker }).showSaveFilePicker?.bind(window)

// Authorize one recording at a time so that links do not expire during long exports.
async function* files(rows: Recording[], signal: AbortSignal, progress: (n: number) => void) {
  for (const [i, row] of rows.entries()) {
    progress(i + 1)
    const clip = await loadRecording({ recordingId: row.id }, signal)
    const response = await fetch(clip.videoUrl, { signal })
    if (!response.ok || !response.body || Number(response.headers.get('content-length')) !== row.byte_size) {
      throw new Error('Could not download “' + row.title + '”. Retry the export.')
    }
    const prefix = row.id + '/'
    const lastModified = new Date(row.created_at)
    yield { name: prefix + 'recording.' + row.content_type.slice(6), input: response.body, lastModified }
    if (clip.transcript) yield { name: prefix + 'transcript.txt', input: clip.transcript, lastModified }
    const { id, title, created_at, view_count, duration_seconds } = row
    yield { name: prefix + 'recording.json', input: JSON.stringify({ id, title, created_at, view_count, duration_seconds }, null, 2) }
  }
}

export function ExportLibrary({ id }: { id: string }) {
  const job = useAction()
  const abort = useRef<AbortController | null>(null)
  const [status, setStatus] = useState('')
  const [parts, setParts] = useState<Recording[][]>([])
  useEffect(() => () => abort.current?.abort(), [])
  async function download(rows: Recording[], part: number) {
    const controller = new AbortController()
    abort.current = controller
    const suggestedName = 'Arrowclip-' + id + '-' + part + '.zip'
    try {
      const handle = await save?.({ suggestedName })
      const archive = downloadZip(files(rows, controller.signal, n => setStatus(`Exporting ${n} of ${rows.length}`)))
      if (handle) {
        await archive.body!.pipeTo(await handle.createWritable(), { signal: controller.signal })
      } else {
        const anchor = document.createElement('a')
        anchor.download = suggestedName
        anchor.href = URL.createObjectURL(await archive.blob())
        anchor.click()
        setTimeout(() => URL.revokeObjectURL(anchor.href), 60_000)
      }
      setStatus('Export complete')
    } catch (failure) {
      setStatus('')
      if (!controller.signal.aborted && !(failure instanceof DOMException && failure.name === 'AbortError')) throw failure
    } finally {
      controller.abort()
      abort.current = null
    }
  }
  return <div className="stack">
    <div className="row">
      <button className="button" disabled={job.busy} onClick={() => void job.run(async () => {
        setStatus('')
        setParts([])
        const rows = (await api<Recording[]>(`/workspaces/${id}/recordings`)).filter(r => r.status === 'ready')
        if (!rows.length) return setStatus('No recordings to export.')
        // Browsers without streamed disk writes download separate bounded archives.
        const groups: Recording[][] = [[]]
        let size = 0
        for (const row of rows) {
          if (!save && size && size + row.byte_size > 512 * 1024 ** 2) {
            groups.push([])
            size = 0
          }
          groups[groups.length - 1].push(row)
          size += row.byte_size + 800_000
        }
        if (groups.length === 1) await download(rows, 1)
        else setParts(groups)
      })}>Export Recordings And Transcripts</button>
      {job.busy && <button className="button quiet" onClick={() => abort.current?.abort()}>Cancel</button>}
    </div>
    {!!parts.length && <div className="row">{parts.map((rows, index) =>
      <button key={index} className="button" disabled={job.busy} onClick={() => void job.run(() => download(rows, index + 1))}>
        Download Part {index + 1}
      </button>)}</div>}
    {status && <p role="status">{status}</p>}
    <ErrorMessage>{job.error}</ErrorMessage>
  </div>
}
