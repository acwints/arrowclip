const api = process.env.ARROWCLIP_API_ORIGIN ? new URL(process.env.ARROWCLIP_API_ORIGIN) : null
const workspaceHeaders = [
  { key: 'X-Robots-Tag', value: 'noindex, nofollow' },
  { key: 'Referrer-Policy', value: 'no-referrer' },
]

const previewAgents = 'Slackbot|Twitterbot|facebookexternalhit|LinkedInBot|Discordbot|WhatsApp|TelegramBot|Applebot|Googlebot|bingbot|SkypeUriPreview|Iframely|redditbot|Embedly'

if (api && api.protocol !== 'https:') {
  throw new Error('ARROWCLIP_API_ORIGIN must be an HTTPS origin.')
}

export const config = {
  framework: 'vite',
  installCommand: 'npm ci',
  buildCommand: 'npm run build',
  outputDirectory: 'dist',
  redirects: [
    {
      source: '/:path*',
      has: [{ type: 'host', value: 'chalk-rose.vercel.app' }],
      destination: 'https://arrowclip.com/:path*',
      permanent: true,
    },
  ],
  rewrites: [
    { source: '/app', destination: '/app/index.html' },
    { source: '/app/', destination: '/app/index.html' },
    { source: '/privacy', destination: '/privacy/index.html' },
    { source: '/privacy/', destination: '/privacy/index.html' },
    { source: '/support', destination: '/support/index.html' },
    { source: '/support/', destination: '/support/index.html' },
    // Link previews in chat apps and social sites read the recording's title and thumbnail from the API.
    ...(api ? [{
      source: '/v/:token',
      has: [{ type: 'header', key: 'user-agent', value: `.*(${previewAgents}).*` }],
      destination: `${api.origin}/api/share/:token/card`,
    }] : []),
    // Free tools published by WinterOS Growth.
    { source: '/tools/:path*', destination: 'https://winter-growth-production.up.railway.app/site/arrowclip/tools/:path*' },
    { source: '/v/:token', destination: '/app/index.html' },
    ...(api ? [{ source: '/api/:path*', destination: `${api.origin}/api/:path*` }] : []),
  ],
  headers: [
    ...['/app', '/app/', '/app/:path*', '/v/:token'].map(source => ({ source, headers: workspaceHeaders })),
    { source: '/api/:path*', headers: [{ key: 'Cache-Control', value: 'no-store' }] },
  ],
}
