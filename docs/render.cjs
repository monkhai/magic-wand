// Regenerate the README art from the repo root on macOS with Node and ffmpeg.
// npm install --prefix .build/art --no-save playwright-core@1.66.0
// .build/art/node_modules/.bin/playwright-core install chromium
// NODE_PATH=.build/art/node_modules node docs/render.cjs
const { execFileSync } = require('node:child_process')
const { createHash } = require('node:crypto')
const { readFileSync, writeFileSync } = require('node:fs')
const { join } = require('node:path')
const { chromium } = require('playwright-core')

const out = process.env.ART_DIR || 'docs/images'
const posters = ['01-practice', '02-keyboard', '03-scroll', '04-controls', '05-connect']
const icon = 'Shared/Resources/AppIcon.icon/Assets/Wand.png'

// Use the website's italic typeface for the tagline.
function instrumentSerif() {
  const font = execFileSync('curl', ['-fsSL', 'https://magic-wand.monkhai.dev/assets/fonts/instrument-serif-italic.woff2'])
  const FONT_SHA256 = '6ee678c33f388dd7ba59700ebea635deb98821baafd817b09891f7927177f702'
  if (createHash('sha256').update(font).digest('hex') !== FONT_SHA256) {
    throw new Error('The website font changed. Check the lettering before updating the digest.')
  }
  return font.toString('base64')
}

async function draw({ images, font }) {
  const italic = new FontFace('Instrument', 'url(data:font/woff2;base64,' + font + ')', { style: 'italic' })
  document.fonts.add(await italic.load())
  const [icon, ...shots] = await Promise.all(images.map(async data => {
    const img = new Image()
    img.src = 'data:image/png;base64,' + data
    await img.decode()
    return img
  }))
  const system = '-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif'
  const pngs = {}

  function paint(name, w, h, scale, render) {
    const canvas = document.createElement('canvas')
    canvas.width = w * scale
    canvas.height = h * scale
    const c = canvas.getContext('2d')
    c.scale(scale, scale)
    c.imageSmoothingQuality = 'high'
    render(c)
    pngs[name] = canvas.toDataURL().split(',')[1]
  }

  function gradient(c, line, ...colors) {
    const g = c.createLinearGradient(...line)
    colors.forEach((color, i) => g.addColorStop(i / (colors.length - 1), color))
    return g
  }

  function frame(c, shape, image, x, y, w, h, shadow) {
    c.save()
    c.shadowColor = 'rgba(0,0,0,.38)'
    c.shadowBlur = shadow
    c.shadowOffsetY = shadow * 0.62
    c.fillStyle = '#191917'
    c.fill(shape)
    c.restore()
    c.save()
    c.clip(shape)
    c.drawImage(image, x, y, w, h)
    c.lineWidth = 3
    c.strokeStyle = 'rgba(255,255,255,.26)'
    c.stroke(shape)
    c.restore()
  }

  // The store artwork already includes the metal rims. Clip to their outlines
  // in the original 1320 × 2868 posters, including the phone's side buttons.
  function phone(c, shot, cx, cy, width) {
    const keyboard = shot === shots[1]
    const [x, y, w, h] = keyboard ? [40, 0, 1240, 1778] : [205, 861, 910, 1915]
    const body = new Path2D()
    body.roundRect(x, y, w, h, keyboard ? [0, 0, 202, 202] : 148)
    const keys = keyboard ? [[35, 0, 88], [35, 135, 188], [1278, 4, 261]]
                          : [[200, 1398, 137], [200, 1570, 138], [1113, 1474, 192]]
    for (const [left, top, height] of keys) body.roundRect(left, top, 7, height, 3)
    c.save()
    c.translate(cx, cy)
    c.rotate(13 * Math.PI / 180)
    c.scale(width / w, width / w)
    c.translate(-x - w / 2, -y - h / 2)
    frame(c, body, shot, 0, 0, shot.width, shot.height, 38)
    c.restore()
  }

  function hero(c, dark) {
    const paper = new Path2D()
    paper.roundRect(0, 0, 1800, 780, 46)
    c.clip(paper)
    c.fillStyle = gradient(c, [40, 60, 1190, 720], ...(dark
      ? ['#292929', '#181818', '#101010'] : ['#faf8f4', '#f3f0e9', '#e3ded4']))
    c.fill(paper)

    // Each crease radiates from the same point behind the front phone.
    function fold(x, y, u, v, light, shade) {
      const face = new Path2D()
      face.moveTo(1160, 430)
      face.lineTo(x, y)
      face.lineTo(u, v)
      face.closePath()
      c.fillStyle = gradient(c, [x, y, u, v], ...(dark ? shade : light))
      c.fill(face)
    }
    fold(510, -1, 1200, -1, ['#fffdf9', '#d3ccc1'], ['#333332', '#202020'])
    fold(1200, -1, 1801, -1, ['#c5bdaf', '#faf8f4'], ['#161616', '#484644'])
    fold(1801, -1, 1801, 510, ['#e6e0d5', '#b6ad9d'], ['#373532', '#242321'])
    fold(1801, 510, 1801, 781, ['#fffaf1', '#d6cfc2'], ['#45423e', '#252523'])
    fold(1801, 781, 1330, 781, ['#c4bbac', '#efeae1'], ['#181818', '#343331'])
    fold(1330, 781, 510, 781, ['#ded8cc', '#fffdfa'], ['#242322', '#363634'])

    phone(c, shots[1], 1615, 198, 400)
    phone(c, shots[0], 1160, 390, 323)

    const tile = new Path2D()
    tile.roundRect(120, 154, 154, 154, 37)
    frame(c, tile, icon, 120, 154, 154, 154, 24)
    c.fillStyle = dark ? '#faf8f4' : '#191917'
    c.font = '600 146px ' + system
    c.letterSpacing = '-6.6px'
    c.fillText('MagicWand', 109, 486)
    c.fillStyle = dark ? '#e3d9c9' : '#655a4c'
    c.font = 'italic 76px Instrument'
    c.letterSpacing = '-1.3px'
    c.fillText('Everybody needs some help.', 117, 590)
  }
  paint('hero', 1800, 780, 1, c => hero(c, false))
  paint('hero-dark', 1800, 780, 1, c => hero(c, true))

  // Center the shorter second row. Keep the original captions and proportions.
  paint('screenshots', 1680, 2376, 1, c => {
    shots.forEach((shot, i) => {
      const x = 30 + (i % 3) * 550 + (i >= 3 ? 275 : 0)
      const y = 36 + Math.floor(i / 3) * 1168
      const card = new Path2D()
      card.roundRect(x, y, 520, 1130, 36)
      frame(c, card, shot, x, y, 520, 1130, 16)
    })
  })

  function button(name, title, symbol, width, background, foreground) {
    paint(name, width, 44, 3, c => {
      c.beginPath()
      c.roundRect(0.5, 0.5, width - 1, 43, 22)
      c.fillStyle = background
      c.strokeStyle = '#89857b80'
      c.fill()
      c.stroke()
      c.fillStyle = c.strokeStyle = foreground
      c.font = '550 15px ' + system
      c.letterSpacing = '-.25px'
      const x = (width - c.measureText(title).width - 26) / 2
      c.fillText(title, x + 26, 27.2)
      c.translate(x, 13)
      c.lineWidth = 1.5
      c.lineCap = c.lineJoin = 'round'
      c.stroke(new Path2D(symbol))
    })
  }
  const circle = 'M9 1.5a7.5 7.5 0 1 1 0 15a7.5 7.5 0 1 1 0-15Z'
  button('website', 'Website', circle + 'M1.5 9h15M9 1.5c-4 4-4 11 0 15c4-4 4-11 0-15', 120, '#282827', '#fcfbf9')
  button('mac', 'Download for Mac', 'M9 1v10m-4-4 4 4 4-4M2 11v3q0 2 2 2h10q2 0 2-2v-3', 188, '#e6ddcc', '#201f1c')
  button('store', 'App Store (coming soon)', circle + 'M9 5v4l3 2', 225, '#282827', '#e5e2dd')
  return pngs
}

async function main() {
  const font = instrumentSerif()
  const images = [icon, ...posters.map(name => 'docs/images/' + name + '.png')]
    .map(file => readFileSync(file, 'base64'))
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH })
  try {
    const page = await browser.newPage()
    const files = await page.evaluate(draw, { images, font })
    for (const [name, data] of Object.entries(files)) {
      writeFileSync(join(out, name + '.png'), data, 'base64')
    }
  } finally {
    await browser.close()
  }
  // Apply a 48 px corner radius before building the palette. Hold the final
  // fold for 90 hundredths of a second before the animation loops.
  const filter = [
    "nullsrc=s=480x480:d=0.04,format=gray,geq=lum='if(lte(hypot(max(abs(X-239.5)-192,0),max(abs(Y-239.5)-192,0)),48),255,0)'[mask]",
    '[0:v]fps=30,scale=480:480:in_color_matrix=bt709:flags=lanczos,format=rgb24[v]',
    '[v][mask]alphamerge,split[a][b]',
    '[a]palettegen=reserve_transparent=1:stats_mode=full[p]',
    '[b][p]paletteuse=dither=none:diff_mode=rectangle'
  ].join(';')
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-i', 'iOS/Welcome/FoldingWand.mp4', '-an', '-map_metadata', '-1',
    '-filter_complex', filter, '-loop', '0', '-final_delay', '90', join(out, 'folding-wand.gif')])
}

main().catch(error => {
  console.error(error)
  process.exitCode = 1
})
