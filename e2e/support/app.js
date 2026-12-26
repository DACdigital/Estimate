import {test as base, expect} from "@playwright/test"
import {randomUUID} from "node:crypto"

export {expect}

export const EPICS = [
  {
    name: "Sign-in",
    tasks: [
      {name: "Login form", priority: "must"},
      {name: "Password reset", priority: "should"},
      {name: "Audit log", priority: "must"},
    ],
  },
  {
    name: "Billing",
    tasks: [
      {name: "Invoices", priority: "must"},
      {name: "Reminders", priority: "could"},
    ],
  },
]

export const test = base.extend({
  // Every test also fails on an uncaught exception, a console error or a
  // blocked resource (Content Security Policy) on any of its pages.
  context: async ({context}, use) => {
    const problems = []
    context.on("weberror", (e) => problems.push(String(e.error())))
    context.on("console", (m) => m.type() === "error" && problems.push(m.text()))
    await use(context)
    expect(problems).toEqual([])
  },

  // An estimation with EPICS, open in the estimator of a new organization.
  estimator: async ({page}, use) => {
    await signUp(page)
    await createCustomer(page)
    await createProject(page)
    await importEstimation(page, "First estimate", {epics: EPICS})
    await use(new Estimator(page))
  },
})

export class Estimator {
  constructor(page) {
    this.page = page
  }

  // The row of a task or an epic.
  row(name) {
    return this.page.locator("tr[data-id]").filter({has: this.page.getByText(name, {exact: true})})
  }

  // The hours of the first role.
  cell(task) {
    return this.row(task).locator("td").nth(1)
  }

  // The task's total.
  hours(task) {
    return this.row(task).locator("td").nth(-2)
  }

  cost(task) {
    return this.row(task).locator("td").nth(-1)
  }

  async openCell(task) {
    await this.cell(task).getByRole("button").click()
    await expect(this.cell(task).getByRole("spinbutton")).toBeFocused()
  }

  async typeHours(task, hours) {
    await this.openCell(task)
    await this.page.keyboard.type(hours)
    await this.page.keyboard.press("Enter")
  }

  dragBelow(name, target) {
    return drag(this.page, this.row(name), this.row(target), (box) => box.y + box.height - 2)
  }

  dragAbove(name, target) {
    return drag(this.page, this.row(name), this.row(target), (box) => box.y + 2)
  }

  async togglePriority(title) {
    await this.page.locator("#priority-filter").getByTitle(title, {exact: true}).click()
  }

  async expectTasks(names) {
    await expect(this.page.locator("[id^=task-name-]")).toHaveText(names)
  }
}

// Drags a row by its handle to the height that dropY picks in the target's box.
export async function drag(page, row, target, dropY) {
  const settled = () => expect(page.locator("[data-id][style*='transform']")).toHaveCount(0)
  await row.hover()
  const handle = await row.locator(".drag-handle").boundingBox()
  const x = handle.x + handle.width / 2
  const y = dropY(await target.boundingBox())
  await page.mouse.move(x, handle.y + handle.height / 2)
  await page.mouse.down()
  await page.mouse.move(x, y, {steps: 10})
  // Sortable ignores the pointer while a row slides into its new place, so move
  // once more when nothing slides.
  await settled()
  await page.mouse.move(x, y - 1)
  await page.mouse.move(x, y)
  await settled()
  await page.mouse.up()
}

export async function open(page, path) {
  await page.goto(path)
  await connected(page)
}

// The same estimation in a second tab. It shows a change only after the server
// has stored it, whatever the browser did to the first tab on its own.
export async function secondTab(estimator) {
  const page = await estimator.page.context().newPage()
  await open(page, estimator.page.url())
  return new Estimator(page)
}

export async function reload(page) {
  await page.reload()
  await connected(page)
}

// Until the socket is up, the page ignores clicks and keys.
export async function connected(page) {
  await expect(page.locator("[data-phx-main]")).toHaveClass(/phx-connected/)
}

// Ends on the dashboard of a new organization.
export async function signUp(page) {
  await open(page, "/users/register")
  await page.locator("[name='user[name]']").fill("Test User")
  await page.locator("[name='user[email]']").fill(`${randomUUID()}@example.com`)
  await page.locator("[name='user[password]']").fill("hello_world!")
  await page.locator("[name='organization[name]']").fill("Test Organization")
  await page.getByRole("button", {name: "Create Account"}).click()
  await page.locator("a[href^='/org/']").first().click()
  await page.waitForURL(/\/org\/[0-9a-f-]{36}/)
}

export function orgPath(page) {
  return page.url().match(/\/org\/[0-9a-f-]{36}/)[0]
}

async function createCustomer(page) {
  await open(page, `${orgPath(page)}/customers/new`)
  const form = page.locator("#customer-form")
  await form.locator("[name='customer[key]']").fill("ACME")
  await form.locator("[name='customer[name]']").fill("Acme")
  await form.getByRole("button", {name: "Add Customer"}).click()
  await expect(form).toBeHidden()
}

async function createProject(page) {
  await open(page, `${orgPath(page)}/projects/new`)
  const form = page.locator("#project-form")
  await form.locator("[name='project[customer_id]']").selectOption({label: "ACME - Acme"})
  await form.locator("[name='project[name]']").fill("Customer portal")
  await form.getByRole("button", {name: "Create Project"}).click()
  await page.waitForURL(/\/projects\/[0-9a-f-]{36}$/)
}

// From the project page or one of its estimations; ends in the estimator.
export async function importEstimation(page, name, json) {
  const project = page.url().match(/\/org\/[^/]+\/projects\/[0-9a-f-]{36}/)[0]
  await open(page, `${project}/estimations/new`)
  await page.getByRole("button", {name: "Import JSON"}).click()
  await page.locator("#json-file-input").setInputFiles({
    name: "estimate.json",
    mimeType: "application/json",
    buffer: Buffer.from(JSON.stringify(json)),
  })
  await expect(page.getByText("tasks will be imported")).toBeVisible()
  const form = page.locator("#new-estimation-form")
  await form.locator("[name='estimation[name]']").fill(name)
  await form.getByRole("button", {name: "Create"}).click()
  await page.waitForURL(/\/estimator$/)
  await connected(page)
}
