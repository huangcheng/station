// Browser fixture for production bundles. Uses generated audio and in-memory responses.
const { chromium } = require(process.argv[2] || "playwright")
const { execFileSync } = require("node:child_process")
const assert = require("node:assert/strict")
const path = require("node:path")
const dist = path.resolve(__dirname, "../console/frontend/dist")
const tone = execFileSync("ffmpeg", [
  "-v",
  "error",
  "-f",
  "lavfi",
  "-i",
  "sine=frequency=440:duration=30",
  "-f",
  "mp3",
  "pipe:1",
])
const now = Math.floor(Date.now() / 1000)
const node = "edge@radio"
const network = {
  node: "station@radio",
  uptime: 5400,
  version: "0.1",
  memory_bytes: 45000000,
  peers: [{ node, connected: true, configured: true }],
  mounts: [{ mount: "/city", owner: node, listeners: 2 }],
}
const fleet = {
  network,
  profiles: {
    [node]: { label: "East", region: "East", description: "", capacity: 100, maintenance_until: 0 },
  },
  members: {
    [node]: {
      id: 7,
      revision: 3,
      role: "hybrid",
      phase: "active",
      mode: "active",
      listeners: 2,
      seen: now,
      metrics: {
        manage: true,
        agent: { current: "a".repeat(64), staged: "b".repeat(64), previous: "c".repeat(64) },
        rtt_ms: 35,
        peers: [network.node],
        cpu: 14,
        memory_bytes: 21000000,
        tx_bps: 192000,
        rx_bps: 120000,
        version: "0.1",
        uptime: 3865,
      },
    },
  },
  at: now,
}
const rules = {
  available: true,
  online: true,
  known: ["/city", "/night"],
  rules: [
    {
      name: "fm",
      label: "City FM",
      primary: "/city",
      standby: "/night",
      enabled: true,
      revision: 1,
      selected: "/city",
      reason: "Primary",
      recovery: { owner: node, target: "/night", reason: "Standby" },
    },
  ],
}
async function run() {
  const browser = await chromium.launch({ executablePath: process.env.STATION_CHROMIUM })
  const served = []
  // Chromium follows the redirect directly, outside the Playwright route.
  const streams = require("node:http").createServer((req, res) => {
    if (!["/city", "/night"].includes(req.url)) {
      res.writeHead(404)
      res.end()
      return
    }
    served.push(req.url)
    res.writeHead(200, { "Content-Type": "audio/mpeg", "Cache-Control": "no-store" })
    res.end(tone)
  })
  await new Promise((resolve) => streams.listen(0, "127.0.0.1", resolve))
  const origin = "http://127.0.0.1:" + streams.address().port
  try {
    for (const width of [360, 390, 1280]) {
      const page = await browser.newPage({
        viewport: { width, height: 900 },
        serviceWorkers: "block",
        reducedMotion: "reduce",
      })
      const errors = [],
        requests = []
      served.length = 0
      let chosen = "/city"
      const scheduleRequests = []
      const edits = []
      const program = {
        name: "dusk",
        mount: "/dusk",
        status: "playing",
        tracks: 1,
        listeners: 0,
        revision: "v2",
        order: "sorted",
        entries: [{ type: "genre", value: "Jazz" }],
      }
      page.on("pageerror", (e) => errors.push(e.message))
      page.on("requestfailed", (r) => console.log(r.url(), r.failure()?.errorText))
      page.setDefaultTimeout(9000)
      await page.route("**/*", async (r) => {
        const url = new URL(r.request().url())
        const p = url.pathname
        if (p === "/api/fleet/7/agent") {
          edits.push([p, r.request().method(), r.request().postDataJSON()])
          return r.fulfill({ json: { status: "Queued" } })
        }
        if (p.startsWith("/api/devices/7/") && r.request().method() !== "GET") {
          edits.push([p, r.request().method(), r.request().postDataJSON()])
        }
        if (p.startsWith("/api/schedule") && r.request().method() !== "GET") {
          scheduleRequests.push([p, r.request().method(), r.request().postDataJSON()])
        }
        const data = {
          "/api/session": { authenticated: true, role: "operator" },
          "/api/fleet": fleet,
          "/api/devices": [{ id: 7, label: "East", node, ready: true }],
          "/api/playlists": [{ ...program, name: "gateway", mount: "/gateway" }],
          "/api/devices/7/playlists": [program],
          "/api/devices/7/playlists/dusk": program,
          "/api/devices/7/playlists/preview": { tracks: 1, sample: [] },
          "/api/devices/7/library/genres": ["Jazz"],
          "/api/devices/7/library/roots": { roots: [], allowed: ["/media/tone"], revision: "r1" },
          "/api/devices/7/library/tracks": [],
          "/api/devices/7/schedule": { schedule: null, revision: 1, available: true, status: "Disabled" },
          "/api/cluster": { network, members: [], events: [], persistent: true },
          "/api/cluster/invite": {
            node: "studio@studio",
            token: "single-use-token",
            expires: now + 900,
            sha256: "a".repeat(64),
          },
          "/api/fleet/history": Array.from({ length: 40 }, (_, i) => ({
            at: now - i * 5,
            rtt_ms: 18 + (i % 7),
          })),
          "/api/routes": rules,
          "/api/schedule": { available: true, schedule: null, status: "Disabled" },
          "/api/schedule/preview": {
            windows: [{ at: "2027-01-01T09:00+00:00", label: "Morning", order: "shuffle", tracks: 0 }],
            remaining: 0,
          },
          "/api/changes": [],
          "/api/operations": {
            enabled: true,
            checks: [{ subject: "Gateway", issue: null, at: now }],
            incidents: [],
            switches: [],
            average: 1.5,
            audience: { seconds: 2400, listener_hours: 1 },
            bytes_sent: 123456789,
            peak: 3,
            samples: 90,
            failures: 2,
            threshold: -55,
            interval: 30,
          },
          "/api/regions/fm": [{ region: "East", origin: "https://edge.radio.example.com" }],
          "/api/channels": [
            { name: "fm", label: "City FM", mount: chosen, regions: ["East"], artwork: "/api/artwork/fm" },
          ],
          "/status-json.xsl": {
            icestats: {
              source: [
                { mount: "/city", title: "First tone" },
                { mount: "/night", title: "Second tone" },
              ],
            },
          },
        }
        if (data[p]) return r.fulfill({ json: data[p], headers: { "Access-Control-Allow-Origin": "*" } })
        if (p === "/api/tune/fm") {
          requests.push(url.search)
          return r.fulfill({ status: 307, headers: { location: chosen, "cache-control": "no-store" } })
        }
        if (p === "/city" || p === "/night") return r.continue()
        if (p === "/api/artwork/fm") return r.fulfill({ path: path.join(dist, "assets/station-icon.png") })
        if (p.startsWith("/api/")) errors.push(p)
        return r.fulfill({
          path: path.join(
            dist,
            p.startsWith("/assets/") || p === "/favicon.svg" || p === "/radio.webmanifest" ? p : "index.html",
          ),
        })
      })
      async function fit(name) {
        await page.evaluate(() => document.fonts.ready)
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width, name)
        if (process.env.STATION_SCREENSHOTS)
          await page.screenshot({
            path: path.join(process.env.STATION_SCREENSHOTS, name + width + ".png"),
            fullPage: true,
          })
      }
      for (const [slug, text] of [
        ["fleet", "Topology"],
        ["operations", "Current checks"],
        ["routing", "City FM"],
        ["programming", "Add time slot"],
      ]) {
        await page.goto(origin + "/console/" + slug)
        await page.getByText(text, { exact: true }).first().waitFor()
        if (slug === "fleet") {
          await page.getByRole("button", { name: /East/ }).click()
          for (const [name, action, build] of [
            ["Upgrade agent", "upgrade", "b"],
            ["Roll back agent", "rollback", "c"],
          ]) {
            page.once("dialog", (dialog) => {
              assert.ok(dialog.message().includes(build.repeat(64)))
              return dialog.accept()
            })
            await Promise.all([
              page.waitForResponse((r) => r.url().endsWith("/api/fleet/7/agent")),
              page.getByRole("button", { name }).click(),
            ])
            assert.deepEqual(edits.at(-1), [
              "/api/fleet/7/agent",
              "POST",
              {
                action,
                current: "a".repeat(64),
                target: build.repeat(64),
                revision: 3,
              },
            ])
          }
        }
        if (slug === "routing") {
          await page.getByText(/can use/).waitFor()
          await page.getByRole("button", { name: "Edit" }).click()
        }
        if (slug === "programming") {
          await page.getByLabel("Playback order").selectOption("shuffle")
          await page.getByText("Preview 24 hours").click()
          await page.getByText(/No matches · keep current playlist/).waitFor()
          assert.equal(scheduleRequests.length, 1)
          assert.deepEqual(scheduleRequests[0].slice(0, 2), ["/api/schedule/preview", "POST"])
          assert.equal(scheduleRequests[0][2].daily[0].order, "shuffle")
          await page.getByLabel("Program label").fill("Evening")
          assert.equal(await page.getByLabel("Schedule preview").count(), 0)
        }
        await fit(slug)
      }
      await page.goto(origin + "/console/fleet")
      await page.getByRole("button", { name: /East/ }).click()
      const broadcasts = page.getByRole("navigation", { name: "Manage broadcasts" })
      await broadcasts.getByText("Playlists").click()
      await page.getByRole("link", { name: "dusk", exact: true }).click()
      await page.getByText("Skip track", { exact: true }).waitFor()
      await page.waitForFunction(() => document.querySelector("select")?.value === "7")
      await page.waitForSelector('button[type="submit"]:enabled')
      await fit("device-editor")
      page.once("dialog", (dialog) => dialog.accept())
      await page.getByRole("button", { name: /save/i }).first().click()
      await page.getByRole("link", { name: "dusk", exact: true }).waitFor()
      assert.equal(edits.at(-1)[0], "/api/devices/7/playlists/dusk")
      assert.equal(edits.at(-1)[2].revision, "v2")
      const picker = page.getByRole("combobox", { name: "Device", exact: true })
      await picker.selectOption("")
      await page.getByRole("link", { name: "gateway", exact: true }).waitFor()
      assert.equal(await page.getByRole("link", { name: "dusk", exact: true }).count(), 0)
      await picker.selectOption("7")
      await page.getByRole("link", { name: "dusk", exact: true }).waitFor()
      assert.equal(await page.getByRole("link", { name: "gateway", exact: true }).count(), 0)
      await page.goto(origin + "/library#device-error")
      await page.getByText(/Invalid device link/).waitFor()
      await page.goto(origin + "/library#device-7")
      await page.getByLabel("Folder to mount").selectOption("/media/tone")
      await Promise.all([
        page.waitForResponse(
          (r) => r.url().endsWith("/api/devices/7/library/roots") && r.request().method() === "PUT",
        ),
        page.getByRole("button", { name: "Mount", exact: true }).click(),
      ])
      assert.deepEqual(edits.at(-1), [
        "/api/devices/7/library/roots",
        "PUT",
        { roots: ["/media/tone"], revision: "r1" },
      ])
      await fit("device-library")
      await page.goto(origin + "/console/programming#device-7")
      await page.getByText("Add time slot").waitFor()
      assert.equal(await page.getByText("Publish labels and recent titles").count(), 0)
      await fit("device-program")
      await page.goto(origin + "/console/fleet")
      await page.getByText("Connect device", { exact: true }).click()
      await page.getByRole("dialog").waitFor()
      await fit("device-connect")
      await page.getByLabel("Node name", { exact: false }).fill("studio@studio")
      await page.getByRole("button", { name: "Create invitation" }).click()
      await page.getByText("Copy command").waitFor()
      const command = await page.getByText(/curl -fsS/).textContent()
      assert.ok(
        command.includes("--manage") &&
          command.includes("sha256sum") &&
          !command.includes("single-use-token"),
      )
      assert.ok(await page.getByRole("dialog").evaluate((el) => el.scrollWidth <= el.clientWidth + 2))
      await fit("device-command")
      await page.goto(origin + "/listen/~fm")
      await page.getByText("Compare regional servers").click()
      await page.getByText(/Selected for next listen/).waitFor()
      assert.equal(await page.getByLabel("Region on next listen").inputValue(), "East")
      await page.getByRole("button", { name: "Listen", exact: true }).click()
      await page
        .getByText("Listening", { exact: true })
        .first()
        .waitFor()
        .catch(async (e) => {
          console.log(requests, await page.locator(".radio-panel").innerText())
          throw e
        })
      await page.locator(".radio-cover").evaluate((img) => img.decode())
      await fit("channel")
      assert.deepEqual(requests, ["?region=East"])
      chosen = "/night"
      await page.getByRole("heading", { name: "Second tone" }).waitFor()
      await page.waitForFunction(() => {
        const latest = JSON.parse(localStorage.getItem("radio-history"))[0]
        return latest?.title === "Second tone" && latest.channel === "City FM"
      })
      const heard = page.getByRole("region", { name: /Recently heard/ })
      assert.deepEqual(await heard.locator(".radio-track-title").allTextContents(), [
        "Second tone",
        "First tone",
      ])
      assert.equal(await heard.locator("time").count(), 2)
      await page.getByText("Listening", { exact: true }).first().waitFor()
      assert.equal(requests.length, 2)
      assert.deepEqual(served, ["/city", "/night"])
      await page.getByText("Stop", { exact: true }).click()
      assert.deepEqual(errors, [])
      console.log(width, "px · fleet, operations, routing, schedule and player handoff passed")
      await page.close()
    }
  } finally {
    await browser.close()
    streams.close()
  }
}
run().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
