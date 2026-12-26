import {defineConfig, devices} from "@playwright/test"

const port = process.env.E2E_PORT || "4010"
const baseURL = `http://localhost:${port}`

export default defineConfig({
  testDir: "./tests",
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
  reporter: process.env.CI ? [["list"], ["html", {open: "never"}]] : "list",
  use: {
    ...devices["Desktop Chrome"],
    baseURL,
    trace: "on-first-retry",
    permissions: ["clipboard-read", "clipboard-write"],
  },
  webServer: {
    command: "./server.sh",
    url: `${baseURL}/readyz`,
    // The first start compiles the application.
    timeout: 10 * 60_000,
    reuseExistingServer: !process.env.CI,
    stdout: process.env.CI ? "pipe" : "ignore",
    gracefulShutdown: {signal: "SIGTERM", timeout: 5_000},
  },
})
