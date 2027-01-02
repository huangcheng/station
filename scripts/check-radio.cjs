// Run after the frontend build. Supply a local Playwright module path as argv[2].
const { chromium } = require(process.argv[2] || "playwright")
const { execFileSync } = require("node:child_process")
const assert = require("node:assert/strict")
const path = require("node:path")
const dist = path.resolve(__dirname, "../console/frontend/dist")
const tone = execFileSync("ffmpeg", [
  "-loglevel",
  "error",
  "-f",
  "lavfi",
  "-i",
  "sine=frequency=440:duration=45",
  "-f",
  "mp3",
  "pipe:1",
])

async function run() {
  const browser = await chromium.launch()
  try {
    for (const width of [390, 1280]) {
      const page = await browser.newPage({ viewport: { width, height: 850 }, reducedMotion: "reduce" })
      const errors = []
      page.setDefaultTimeout(12000)
      page.on("pageerror", (e) => errors.push(e.message))
      let calls = 0
      await page.addInitScript(() => {
        const Native = window.Audio
        window.streams = []
        window.pickerRequests = 0
        window.locationRequests = 0
        Object.defineProperty(navigator, "geolocation", {
          value: { getCurrentPosition: (_, denied) => {
            window.locationRequests++
            denied({ code: 1 })
          } },
        })
        window.Audio = class extends Native {
          webkitShowPlaybackTargetPicker() {
            window.pickerRequests++
          }
          constructor() {
            super()
            window.streams.push(this)
          }
        }
      })
      await page.route("**/*", async (route) => {
        const url = new URL(route.request().url())
        assert.equal(url.origin, "https://radio.example.com")
        const p = url.pathname
        if (p === "/status-json.xsl")
          return route.fulfill({
            json: {
              icestats: {
                source: [
                  { mount: "/city", title: "Test tone", listeners: 1 },
                  { mount: "/bay", title: "Second tone", listeners: 0 },
                ],
              },
            },
          })
        if (p === "/city" || p === "/bay") {
          if (++calls === 1) return route.abort("failed")
          return route.fulfill({ body: tone, contentType: "audio/mpeg" })
        }
        if (p === "/api/channels") return route.fulfill({json:[]})
        if (p === "/radio-sw.js" || p === "/radio.webmanifest") return route.fulfill({path:path.join(dist,p)})
        if (p === "/api/radio/city")
          return route.fulfill({
            json: {
              date: "Test",
              timezone: "UTC",
              programs: [{ start: "06:00", label: "Morning", at: Math.floor(Date.now()/1000)+3600 }],
              recent: [],
            },
          })
        if (p.startsWith("/api/")) errors.push(p)
        return route.fulfill({
          path: path.join(dist, p.startsWith("/assets/") || p === "/favicon.svg" ? p : "index.html"),
        })
      })
      await page.goto("https://radio.example.com/")
      await page.locator('header img[src="/favicon.svg"]').evaluate((img) => img.decode())
      assert.equal(await page.locator('link[rel="apple-touch-icon"]').getAttribute("href"), "/assets/apple-touch-icon.png")
      await page.getByRole("button", { name: "Listen", exact: true }).click()
      await page.waitForFunction(() => window.streams.some((a) => !a.paused && a.currentTime > 0.3))
      assert.equal(calls, 2)
      await page.getByRole("button", { name: "Choose playback device" }).click()
      assert.equal(await page.evaluate(() => window.pickerRequests), 1)
      await page.getByLabel("Sleep timer").selectOption("15")
      await page.getByLabel("Sleep timer").selectOption("0")
      await page.getByText("Open 3D studio").click()
      await page
        .getByText(/Resume motion|3D unavailable/)
        .first()
        .waitFor({ timeout: 30000 })
      if (await page.locator(".radio-canvas canvas").count()) {
        assert.equal(await page.evaluate(() => window.locationRequests), 0)
        await page.getByLabel("Studio lighting").selectOption("solar")
        await page.getByText("Location unavailable. Using local time.").waitFor()
        assert.equal(await page.getByLabel("Studio lighting").inputValue(), "clock")
        await page.getByLabel("Studio finish").selectOption("Clay")
        await page.getByLabel("Studio lighting").selectOption("Night")
        await page.locator(".radio-canvas").focus()
        const keys = ["ArrowRight", "ArrowLeft", "ArrowUp", "ArrowDown", "=", "+", "-", "Home"]
        for (const key of keys) {
          assert.ok(await page.locator(".radio-canvas").evaluate((element, key) =>
            !element.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles:true, cancelable:true })), key), key)
        }
        console.log(width, "px · WebGL with denied location and camera keys passed")
        if (process.env.STATION_MEASURE_STUDIO === "1") {
          await page.getByText("Resume motion").click()
          await page.getByText("Pause motion").waitFor()
          const timings = await page.evaluate(async () => {
            const frame = () => new Promise((resolve) => requestAnimationFrame(resolve))
            for (let i = 0; i < 5; i++) await frame()
            let last = await frame()
            const intervals = []
            for (let i = 0; i < 60; i++) {
              const now = await frame()
              intervals.push(now - last)
              last = now
            }
            intervals.sort((a, b) => a - b)
            return { medianMs: intervals[29].toFixed(1), p95Ms: intervals[56].toFixed(1) }
          })
          const session = await page.context().newCDPSession(page)
          const { usedSize } = await session.send("Runtime.getHeapUsage")
          await session.detach()
          console.log({ browser: browser.version(), width, ...timings, jsHeapMiB: (usedSize / 1048576).toFixed(1) })
        }
        await page
          .locator(".radio-canvas canvas")
          .evaluate((canvas) => canvas.dispatchEvent(new Event("webglcontextlost")))
        await page.getByText("3D unavailable").waitFor()
      } else if (process.env.STATION_MEASURE_STUDIO === "1") {
        throw new Error("WebGL unavailable for studio measurement")
      }
      assert.equal(calls, 2)
      assert.equal(await page.evaluate(() => window.streams.filter((a) => !a.paused).length), 1)
      await page.getByText("Simple player").click()
      await page.locator("summary").click()
      await page.getByText(/06:00 · Morning/).waitFor()
      const link = await page.getByRole("link", { name: "Add Morning to calendar" }).getAttribute("href")
      assert.match(decodeURIComponent(link), /URL:https:\/\/radio.example.com\/listen\/city\r\n/)
      await page.getByRole("button", { name: "bay Second tone" }).click()
      await page.waitForFunction(() =>
        window.streams.some((a) => !a.paused && a.src.endsWith("/bay") && a.currentTime > 0.2),
      )
      assert.equal(await page.evaluate(() => window.streams.filter((a) => !a.paused).length), 1)
      await page.getByText("Stop", { exact: true }).click()
      assert.equal(await page.evaluate(() => window.streams.filter((a) => !a.paused).length), 0)
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
      assert.deepEqual(errors, [])
      console.log(width, "px · retry, studio, guide, channel switch, disconnect passed")
      await page.close()
    }
  } finally {
    await browser.close()
  }
}
run().catch((error) => {
  console.error(error)
  process.exitCode = 1
})
