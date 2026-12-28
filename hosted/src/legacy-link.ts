const params = new URLSearchParams(window.location.hash.slice(1))

if (params.has('join') || params.has('watch')) {
  const app = new URL('/app/', window.location.origin)
  app.hash = window.location.hash
  window.location.replace(app.href)
}
