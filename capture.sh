#!/usr/bin/env bash
set -euo pipefail

run() {
  /usr/bin/time -p "$@"
}

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL.}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to an evidence directory outside the project.}"

/usr/bin/time -p node --input-type=module - "$PROJECT_DIR" "$CAPTURE_URL" "$CAPTURE_DIR" <<'NODE'
import { createRequire } from 'node:module'
import { mkdirSync, realpathSync } from 'node:fs'
import { join, resolve, relative, isAbsolute } from 'node:path'
import { pathToFileURL } from 'node:url'
import { performance } from 'node:perf_hooks'
import { readFileSync } from 'node:fs'

const [projectArg, captureUrl, captureArg] = process.argv.slice(2)
const projectDir = realpathSync(projectArg)
const captureDir = resolve(captureArg)
const rel = relative(projectDir, captureDir)
if (!rel.startsWith('..') && !isAbsolute(rel)) throw new Error('CAPTURE_DIR must be outside PROJECT_DIR.')
let parsedUrl
try { parsedUrl = new URL(captureUrl) } catch { throw new Error('CAPTURE_URL must be an absolute HTTP(S) URL.') }
if (!['http:', 'https:'].includes(parsedUrl.protocol)) throw new Error('CAPTURE_URL must use HTTP or HTTPS.')

async function timed(label, operation) {
  const start = performance.now()
  try { return await operation() }
  finally { console.log(`${label}: ${(performance.now() - start).toFixed(0)}ms`) }
}

const playwrightDir = join(process.env.HOME, '.local/share/omgithub-playwright')
const require = createRequire(join(playwrightDir, 'package.json'))
const { chromium } = require('playwright')
const configPath = join(playwrightDir, process.platform === 'darwin' ? 'metal.json' : 'linux.json')
const config = JSON.parse(readFileSync(configPath, 'utf8'))
if (process.platform === 'linux') process.env.DISPLAY ||= ':' + readFileSync(join(playwrightDir, 'display'), 'utf8').trim()

let browser
let exitCode = 1
try {
  await timed('create capture directory', () => mkdirSync(captureDir, { recursive: true }))
  try {
    browser = await timed('launch browser', () => chromium.launch({ ...config.browser.launchOptions, timeout: 30000 }))
  } catch (error) {
    console.error(`Browser infrastructure failure: ${error.message}`)
    exitCode = 75
    throw error
  }

  const page = await timed('create browser page', () => browser.newPage({ viewport: { width: 1280, height: 800 } }).catch(error => {
    error.captureExitCode = 75
    throw error
  }))
  page.setDefaultTimeout(20000)
  const pageErrors = []
  page.on('pageerror', error => pageErrors.push(error.message))
  page.on('console', message => { if (message.type() === 'error') pageErrors.push(message.text()) })

  let response
  try {
    response = await timed('navigate to requested URL', () => page.goto(captureUrl, { waitUntil: 'domcontentloaded', timeout: 45000 }))
  } catch (error) {
    console.error(`Navigation/browser infrastructure failure: ${error.message}`)
    exitCode = 75
    throw error
  }
  if (!response) throw Object.assign(new Error('Navigation returned no document response.'), { captureExitCode: 75 })
  if (response.status() >= 500) throw Object.assign(new Error(`Preview returned HTTP ${response.status()}.`), { captureExitCode: 75 })
  if (!response.ok()) throw new Error(`Preview returned HTTP ${response.status()}.`)

  await timed('wait for rendered content', async () => {
    await page.locator('body').waitFor({ state: 'visible', timeout: 15000 })
    await page.waitForFunction(() => {
      if (document.readyState === 'loading') return false
      const body = document.body
      if (!body) return false
      const text = (body.innerText || '').trim()
      const visibleContent = [...body.querySelectorAll('*')].some(element => {
        const box = element.getBoundingClientRect()
        const style = getComputedStyle(element)
        return box.width > 0 && box.height > 0 && style.display !== 'none' && style.visibility !== 'hidden'
      })
      return Boolean(text || visibleContent)
    }, { timeout: 15000 })
    await page.evaluate(() => Promise.race([document.fonts?.ready || Promise.resolve(), new Promise(resolve => setTimeout(resolve, 5000))]))
    await page.waitForTimeout(700)
  })
  const rendered = await timed('validate rendered page', () => page.evaluate(() => ({
    title: document.title,
    text: (document.body?.innerText || '').trim(),
    visible: [...(document.body?.querySelectorAll('*') || [])].some(element => {
      const box = element.getBoundingClientRect()
      const style = getComputedStyle(element)
      return box.width > 0 && box.height > 0 && style.display !== 'none' && style.visibility !== 'hidden'
    })
  })))
  if (!rendered.text && !rendered.visible) throw new Error('Page loaded but rendered no visible content.')
  if (pageErrors.length) throw new Error(`Browser reported rendering errors: ${pageErrors.join('; ')}`)

  await timed('capture desktop view', () => page.screenshot({ path: join(captureDir, 'final-desktop.png'), fullPage: false, timeout: 30000 }).catch(error => {
    error.captureExitCode = browser.isConnected() ? 1 : 75
    throw error
  }))
  await timed('resize for mobile view', () => page.setViewportSize({ width: 390, height: 844 }))
  await page.waitForTimeout(350)
  await timed('capture mobile view', () => page.screenshot({ path: join(captureDir, 'final-mobile.png'), fullPage: false, timeout: 30000 }).catch(error => {
    error.captureExitCode = browser.isConnected() ? 1 : 75
    throw error
  }))
  console.log(`Captured ${captureUrl} (${rendered.title || 'untitled page'}) to ${captureDir}`)
  exitCode = 0
} catch (error) {
  if (error.captureExitCode) exitCode = error.captureExitCode
  console.error(error)
} finally {
  if (browser) {
    try { await timed('close capture browser', () => browser.close()) }
    catch (error) {
      console.error(`Failed to close capture browser: ${error.message}`)
      if (exitCode === 0) exitCode = 75
    }
  }
}
process.exitCode = exitCode
NODE
