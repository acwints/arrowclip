const params = new URLSearchParams(window.location.hash.slice(1))

if (params.has('join') || params.has('watch')) {
  const app = new URL('/app/', window.location.origin)
  app.hash = window.location.hash
  window.location.replace(app.href)
}

// The public offer follows the same launch gate as checkout.
if (document.querySelector('[data-trial]')) {
  fetch('/api/plan', { cache: 'no-store' }).then(response => response.json()).then(plan => {
    if (!plan.billing) return
    document.querySelectorAll('[data-trial]').forEach(link => { link.textContent = 'Start 7-Day Free Trial' })
    document.querySelector('[data-terms]')!.textContent = '$7.95 per seat per month after the trial. No card to start.'
    document.querySelector('[data-price]')!.textContent = 'Per Seat, Per Month'
    document.querySelector('[data-trial-info]')!.textContent = '7 Days Free, No Card'
  }).catch(() => {})
}
