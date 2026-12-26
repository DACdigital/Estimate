import {drag, expect, open, orgPath, reload, signUp, test} from "../support/app.js"

test("the organization's default roles are reordered by dragging", async ({page}) => {
  await signUp(page)
  await open(page, `${orgPath(page)}/roles`)
  const roles = page.locator("#roles-sortable > [data-id]")
  const ids = await roles.evaluateAll((rows) => rows.map((row) => row.dataset.id))
  const [first, second, ...rest] = ids

  await drag(page, roles.nth(0), roles.nth(1), (box) => box.y + box.height - 2)

  // The first reload may be faster than the save.
  await expect(async () => {
    await reload(page)
    const saved = await roles.evaluateAll((rows) => rows.map((row) => row.dataset.id))
    expect(saved).toEqual([second, first, ...rest])
  }).toPass()
})
