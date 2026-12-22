import { CreateBucketCommand, HeadBucketCommand, S3Client } from '@aws-sdk/client-s3'
import { setTimeout as delay } from 'node:timers/promises'

const endpoint = 'http://127.0.0.1:55436'
const Bucket = 'arrowclip-recordings'
const storage = new S3Client({
  endpoint,
  region: 'us-east-1',
  forcePathStyle: true,
  credentials: { accessKeyId: 'ARROWCLIPLOCAL', secretAccessKey: 'arrowclip-local-key' },
})

try {
  for (let attempt = 0; attempt < 60; attempt++) {
    try {
      const response = await fetch(`${endpoint}/health/ready`, { signal: AbortSignal.timeout(1000) })
      if (response.ok) break
    } catch {
      // Compose starts the service before its HTTP listener is ready.
    }
    if (attempt === 59) throw new Error('The local bucket service did not start.')
    await delay(250)
  }
  try {
    await storage.send(new HeadBucketCommand({ Bucket }))
  } catch (error) {
    if (error.$metadata?.httpStatusCode !== 404) throw error
    await storage.send(new CreateBucketCommand({ Bucket }))
  }
  console.log('Local recording bucket ready.')
} finally {
  storage.destroy()
}
