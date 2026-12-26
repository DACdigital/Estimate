import {EPICS, expect, importEstimation, test} from "../support/app.js"

test("search works from the keyboard", async ({estimator, page}) => {
  await importEstimation(page, "Second estimate", {epics: EPICS})
  const input = page.locator("#global-search-input")
  const results = page.locator("[id^=global-search-result-]")

  await page.keyboard.press("/")
  await expect(input).toBeFocused()
  await page.keyboard.type("est")
  await expect(results).toHaveCount(2)

  await test.step("Escape closes the list for good", async () => {
    await page.keyboard.press("Escape")
    await expect(results).toHaveCount(0)
    await pastDebounce(page)
    await expect(results).toHaveCount(0)
  })

  await test.step("an arrow moves the selection, Enter opens it", async () => {
    await page.keyboard.type("i")
    await expect(results).toHaveCount(2)
    const second = await results.nth(1).getAttribute("href")
    await page.keyboard.press("ArrowDown")
    await pastDebounce(page)
    await page.keyboard.press("Enter")
    await expect(page).toHaveURL(second)
  })
})

// Every keyup sends the query again after a debounce of 150 ms, arrows and
// Escape included. Nothing on the page tells that it had no effect.
async function pastDebounce(page) {
  await page.waitForTimeout(500)
}
