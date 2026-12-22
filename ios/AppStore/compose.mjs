// Frames captures/ into 6.9-inch App Store screenshots.
//   PLAYWRIGHT=<path to playwright-core> node ios/AppStore/compose.mjs
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { fileURLToPath } from 'node:url'
const { chromium } = createRequire(import.meta.url)(process.env.PLAYWRIGHT)
const at = path => new URL(path, import.meta.url)
const data = (path, type) => `data:${type};base64,${readFileSync(at(path), 'base64')}`
const font = data('../../Resources/Fonts/bricolagegrotesque.ttf', 'font/ttf')
const shots = [
  ['record', 'Live Captions While You Record'],
  ['captions', 'Edit Captions And Their Style'],
  ['trim', 'Trim The Start And End'],
  ['copied', 'Copied When You Stop'],
  ['screen', 'Record Your iPhone Screen'],
]
const browser = await chromium.launch({ channel: 'chrome' })
const page = await browser.newPage({ viewport: { width: 1320, height: 2868 } })
for (const [index, [name, title]] of shots.entries()) {
  await page.setContent(`<style>
    @font-face { font-family: Display; src: url(${font}); font-weight: 200 800 }
    body { margin: 0; height: 2868px; background: #ff6858; display: flex; flex-direction: column; align-items: center; overflow: hidden }
    h1 { font: 700 108px/1.04 Display; letter-spacing: -.02em; color: #171311; text-align: center; text-wrap: balance; margin: 0; width: 1130px; height: 430px; display: grid; place-content: center }
    img { width: 1050px; border: 16px solid #171311; border-radius: 160px; display: block; background: #171311 }
  </style><h1>${title}</h1><img src="${data(`captures/${name}.png`, 'image/png')}">`)
  await page.evaluate(() => Promise.all([document.fonts.load('700 108px Display'), document.images[0].decode()]))
  await page.screenshot({ path: fileURLToPath(at(`screenshots/${index + 1}-${name}.png`)) })
}
await browser.close()
