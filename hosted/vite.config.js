import { fileURLToPath } from 'node:url'
import { defineConfig, loadEnv } from 'vite'

// Viewing links (/v/<token>) open the workspace app. Vercel does the same with a rewrite.
const viewingLinks = {
  name: 'arrowclip-viewing-links',
  configureServer(server) {
    server.middlewares.use((request, _response, next) => {
      if (request.url.startsWith('/v/')) request.url = '/app/index.html'
      next()
    })
  },
}

export default defineConfig(({ mode }) => ({
  plugins: [viewingLinks],
  server: {
    proxy: { '/api': loadEnv(mode, process.cwd(), 'ARROWCLIP_').ARROWCLIP_LOCAL_API_ORIGIN || 'http://127.0.0.1:55439' },
  },
  build: {
    rolldownOptions: {
      input: [
        fileURLToPath(new URL('./index.html', import.meta.url)),
        fileURLToPath(new URL('./app/index.html', import.meta.url)),
        fileURLToPath(new URL('./privacy/index.html', import.meta.url)),
        fileURLToPath(new URL('./support/index.html', import.meta.url)),
      ],
    },
  },
}))
