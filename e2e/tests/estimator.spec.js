import {expect, importEstimation, reload, secondTab, test} from "../support/app.js"

test("hours and rates typed in the grid are saved and priced", async ({estimator, page}) => {
  await page.getByRole("button", {name: "$0/h"}).first().click()
  await expect(page.getByRole("spinbutton")).toBeFocused()
  await page.keyboard.type("100")
  await page.keyboard.press("Enter")
  await expect(page.getByRole("button", {name: "$100/h"})).toBeVisible()

  await estimator.typeHours("Login form", "8")
  await expect(estimator.cell("Login form")).toHaveText("8")
  await expect(estimator.cost("Login form")).toHaveText("$800.00")

  await test.step("leaving the cell saves it too", async () => {
    await estimator.openCell("Password reset")
    await page.keyboard.type("1.5")
    await estimator.openCell("Audit log")
    await expect(estimator.cell("Password reset")).toHaveText("1.5")
  })

  await test.step("Escape does not", async () => {
    await page.keyboard.type("99")
    await page.keyboard.press("Escape")
    await expect(estimator.cell("Audit log").getByRole("button")).toBeVisible()
  })

  await test.step("typing replaces the old value", async () => {
    await estimator.typeHours("Login form", "4")
    await expect(estimator.cell("Login form")).toHaveText("4")
  })

  await reload(page)
  await expect(estimator.cell("Login form")).toHaveText("4")
  await expect(estimator.cost("Login form")).toHaveText("$400.00")
  await expect(estimator.hours("Password reset")).toHaveText("1.5")
  await expect(estimator.cell("Audit log")).toHaveText("")
})

test("a change made elsewhere shows up and leaves an open cell alone", async ({estimator}) => {
  const other = await secondTab(estimator)
  await other.openCell("Invoices")
  await other.page.keyboard.type("12")

  await estimator.typeHours("Login form", "8")
  await expect(other.cell("Login form")).toHaveText("8")
  await expect(other.cell("Invoices").getByRole("spinbutton")).toHaveValue("12")

  await other.page.keyboard.press("Enter")
  await expect(estimator.cell("Invoices")).toHaveText("12")
})

test("tasks and epics are reordered by dragging", async ({estimator}) => {
  const other = await secondTab(estimator)

  await estimator.dragBelow("Login form", "Audit log")
  await other.expectTasks(["Password reset", "Audit log", "Login form", "Invoices", "Reminders"])

  await test.step("a task dropped on another epic stays in its own", async () => {
    await estimator.dragBelow("Password reset", "Invoices")
    const order = ["Audit log", "Login form", "Password reset", "Invoices", "Reminders"]
    await other.expectTasks(order)
    await estimator.expectTasks(order)
  })

  await test.step("an epic takes its tasks along", async () => {
    await estimator.dragAbove("Billing", "Sign-in")
    const order = ["Invoices", "Reminders", "Audit log", "Login form", "Password reset"]
    await other.expectTasks(order)
    await estimator.expectTasks(order)
  })
})

test("the priority filter is remembered, and dragging keeps hidden tasks in place", async ({
  estimator,
  page,
}) => {
  const other = await secondTab(estimator)

  await estimator.togglePriority("Should")
  await estimator.expectTasks(["Login form", "Audit log", "Invoices", "Reminders"])
  await reload(page)
  await estimator.expectTasks(["Login form", "Audit log", "Invoices", "Reminders"])

  await estimator.dragBelow("Login form", "Audit log")
  await other.expectTasks(["Audit log", "Password reset", "Login form", "Invoices", "Reminders"])
})

test("a copied estimation can be pasted back as an import", async ({estimator, page}) => {
  await page.getByRole("button", {name: "More actions"}).click()
  await page.getByRole("menuitem", {name: "Copy JSON"}).click()
  // The page says "copied" while the browser may still be writing.
  const clipboard = () => page.evaluate(() => navigator.clipboard.readText())
  await expect.poll(clipboard).not.toBe("")
  const copied = JSON.parse(await clipboard())
  await importEstimation(page, "Copy", copied)
  await estimator.expectTasks([
    "Login form",
    "Password reset",
    "Audit log",
    "Invoices",
    "Reminders",
  ])
})
