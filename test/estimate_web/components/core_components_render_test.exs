defmodule EstimateWeb.CoreComponentsRenderTest do
  # The CoreComponents the app renders today (avatar, flash, input with a field, auth
  # chrome, badge, icon, modal, error, time_ago, project_status_class, translate_error,
  # show/hide). confirm_modal/1 is used by 13 pages and is covered through their LiveView
  # tests. button, table, list, translate_errors and the input types hidden / checkbox /
  # select / textarea are not rendered by any page yet; core_components_variants_test.exs
  # covers them.
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [to_form: 2]
  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias EstimateWeb.CoreComponents, as: CC
  alias Phoenix.LiveView.JS

  defp render(component, assigns) do
    component |> render_component(assigns) |> LazyHTML.from_fragment()
  end

  defp squish(lazy), do: lazy |> LazyHTML.text() |> String.split() |> Enum.join(" ")
  defp one(doc, selector), do: LazyHTML.query(doc, selector)
  defp count(doc, selector), do: doc |> one(selector) |> Enum.count()
  defp attr(doc, selector, name), do: doc |> one(selector) |> LazyHTML.attribute(name)
  defp slot_text(text), do: [%{__slot__: :inner_block, inner_block: fn _, _ -> text end}]

  describe "avatar/1 initials" do
    defp initials(name) do
      render(&CC.avatar/1, name: name, seed: "s") |> squish()
    end

    test "no usable name gives a question mark" do
      assert initials(nil) == "?"
      assert initials("") == "?"
      assert initials("   ") == "?"
    end

    test "an e-mail address gives its first letter, upper-cased" do
      assert initials("alice@example.com") == "A"
    end

    test "one word gives its first letter, several words give first and last initial" do
      assert initials("madonna") == "M"
      assert initials("Ada Byron") == "AB"
      assert initials("ada byron king") == "AK"
      assert initials("  Ada   King  ") == "AK"
    end

    test "size and extra class are applied" do
      doc = render(&CC.avatar/1, name: "Ada Byron", size: :xl, class: "ring-2")

      [classes] = attr(doc, "div", "class")
      assert classes =~ "w-14 h-14 text-xl"
      assert classes =~ "ring-2"

      [small] = attr(render(&CC.avatar/1, name: "Ada", size: :xs), "div", "class")
      assert small =~ "w-6 h-6"
    end

    test "without a seed the name seeds the colour (same name, same colour)" do
      a = render(&CC.avatar/1, name: "Ada Byron")
      b = render(&CC.avatar/1, name: "Ada Byron", seed: "Ada Byron")
      assert attr(a, "div", "class") == attr(b, "div", "class")
    end
  end

  describe "flash/1" do
    test "an :info flash from the flash map renders text, icon, kind and auto-dismiss hook" do
      doc = render(&CC.flash/1, kind: :info, flash: %{"info" => "Saved!"})

      assert attr(doc, "#flash-info", "data-kind") == ["info"]
      assert attr(doc, "#flash-info", "role") == ["alert"]
      assert attr(doc, "#flash-info", "phx-hook") == ["AutoDismiss"]
      assert squish(one(doc, "#flash-info")) =~ "Saved!"
      assert count(doc, "#flash-info .alert-info") == 1
      assert count(doc, "#flash-info .hero-information-circle") == 1
      assert count(doc, "#flash-info .hero-exclamation-circle") == 0
    end

    test "an :error flash is styled as an error and does not auto-dismiss" do
      doc = render(&CC.flash/1, kind: :error, flash: %{"error" => "Boom"})

      assert attr(doc, "#flash-error", "data-kind") == ["error"]
      assert attr(doc, "#flash-error", "phx-hook") == []
      assert count(doc, "#flash-error .alert-error") == 1
      assert count(doc, "#flash-error .hero-exclamation-circle") == 1
      assert squish(one(doc, "#flash-error")) =~ "Boom"
    end

    test "clicking it clears that flash key" do
      doc = render(&CC.flash/1, kind: :error, flash: %{"error" => "Boom"})
      [click] = attr(doc, "#flash-error", "phx-click")
      assert click =~ "lv:clear-flash"
      assert click =~ ~s("key":"error")
    end

    test "no message for its kind renders nothing" do
      assert count(
               render(&CC.flash/1, kind: :info, flash: %{"error" => "other kind"}),
               "#flash-info"
             ) ==
               0

      assert count(render(&CC.flash/1, kind: :info, flash: %{}), "#flash-info") == 0
    end

    test "an inner block wins over the flash map; title and custom id are honoured" do
      doc =
        render(&CC.flash/1,
          id: "my-flash",
          kind: :info,
          title: "Heads up",
          flash: %{"info" => "from the map"},
          inner_block: slot_text("from the slot")
        )

      assert count(doc, "#my-flash") == 1
      text = squish(one(doc, "#my-flash"))
      assert text =~ "Heads up"
      assert text =~ "from the slot"
      refute text =~ "from the map"
    end
  end

  describe "input/1 with a form field (text)" do
    defp field(params) do
      to_form(params, as: :user)[:name]
    end

    test "renders label, name, id, value and no error markup" do
      doc = render(&CC.input/1, field: field(%{"name" => "Ada"}), label: "Name")

      assert squish(one(doc, "label")) == "Name"
      assert attr(doc, "input", "name") == ["user[name]"]
      assert attr(doc, "input", "id") == ["user_name"]
      assert attr(doc, "input", "value") == ["Ada"]
      assert attr(doc, "input", "type") == ["text"]
      assert attr(doc, "input", "class") == ["w-full input"]
      assert count(doc, "p.text-error") == 0
    end

    test "a used field shows each translated error, one element per error, and the error class" do
      f = %{
        field(%{"name" => ""})
        | errors: [{"can't be blank", [validation: :required]}, {"is invalid", []}]
      }

      doc = render(&CC.input/1, field: f, label: "Name")

      messages = doc |> one("p.text-error") |> Enum.map(&squish/1)
      assert messages == ["can't be blank", "is invalid"]
      assert attr(doc, "input", "class") == ["w-full input input-error"]
    end

    test "count-style errors are pluralised through gettext" do
      f = %{
        field(%{"name" => "ab"})
        | errors: [{"should be at least %{count} character(s)", [count: 3, validation: :length]}]
      }

      doc = render(&CC.input/1, field: f)
      assert doc |> one("p.text-error") |> squish() == "should be at least 3 character(s)"
    end

    test "errors of a field the user has not touched are hidden" do
      f = %{field(%{}) | errors: [{"can't be blank", []}]}
      doc = render(&CC.input/1, field: f, label: "Name")

      assert count(doc, "p.text-error") == 0
      assert attr(doc, "input", "class") == ["w-full input"]
    end

    test "explicit class replaces the default, error_class replaces the error class" do
      f = %{field(%{"name" => "x"}) | errors: [{"bad", []}]}
      doc = render(&CC.input/1, field: f, class: "mine", error_class: "mine-error")
      assert attr(doc, "input", "class") == ["mine mine-error"]
    end

    test "a bare input without a field uses the explicit name and value" do
      doc = render(&CC.input/1, name: "q", value: "abc", type: "search", errors: ["oops"])

      assert attr(doc, "input", "name") == ["q"]
      assert attr(doc, "input", "type") == ["search"]
      assert attr(doc, "input", "value") == ["abc"]
      assert doc |> one("p.text-error") |> squish() == "oops"
    end
  end

  describe "error/1" do
    test "renders the message with the warning icon" do
      doc = render(&CC.error/1, inner_block: slot_text("Nope"))

      assert doc |> one("p.text-error") |> squish() == "Nope"
      assert count(doc, "p .hero-exclamation-circle") == 1
    end
  end

  describe "auth chrome" do
    test "auth_header without a subtitle has the larger bottom margin and no paragraph" do
      doc = render(&CC.auth_header/1, title: "Sign in", subtitle: [])

      assert doc |> one("h1") |> squish() == "Sign in"
      assert attr(doc, "h1", "class") |> hd() =~ "mb-8"
      assert count(doc, "p") == 0
    end

    test "auth_header with a subtitle tightens the heading margin and shows the paragraph" do
      doc =
        render(&CC.auth_header/1,
          title: "Forgot?",
          subtitle: slot_text("We will email you")
        )

      assert attr(doc, "h1", "class") |> hd() =~ "mb-2"
      assert doc |> one("p") |> squish() == "We will email you"
    end

    test "auth_submit is a full-width submit button; loading sets phx-disable-with" do
      doc = render(&CC.auth_submit/1, loading: "Working...", inner_block: slot_text("Go"))

      assert attr(doc, "button", "type") == ["submit"]
      assert attr(doc, "button", "phx-disable-with") == ["Working..."]
      assert doc |> one("button") |> squish() == "Go"

      plain = render(&CC.auth_submit/1, inner_block: slot_text("Go"))
      assert attr(plain, "button", "phx-disable-with") == []
    end

    test "oauth_section is the divider plus the Google link to the given href" do
      doc = render(&CC.oauth_section/1, href: "/auth/google")

      assert attr(doc, "a", "href") == ["/auth/google"]
      assert doc |> one("a") |> squish() == "Continue with Google"
      assert squish(doc) =~ "or"
      assert count(doc, "a svg path") == 4
    end

    test "or_divider shows 'or' by default and a custom label when given" do
      assert render(&CC.or_divider/1, %{}) |> one("span") |> squish() == "or"

      custom = render(&CC.or_divider/1, inner_block: slot_text("and then"))
      assert custom |> one("span") |> squish() == "and then"
    end
  end

  describe "icon/1" do
    test "renders the hero class with the default size" do
      doc = render(&CC.icon/1, name: "hero-x-mark")
      assert attr(doc, "span", "class") == ["hero-x-mark size-4"]
    end

    test "takes a custom class instead of the default size" do
      doc = render(&CC.icon/1, name: "hero-x-mark", class: "w-6 h-6 text-error")
      assert attr(doc, "span", "class") == ["hero-x-mark w-6 h-6 text-error"]
    end
  end

  describe "modal/1" do
    test "renders a hidden dialog with namespaced ids, content and a close button" do
      doc = render(&CC.modal/1, id: "m1", inner_block: slot_text("Body text"))

      assert attr(doc, "#m1", "class") |> hd() =~ "hidden"
      assert count(doc, "#m1-bg") == 1
      assert count(doc, "#m1-container") == 1
      assert doc |> one("#m1-content") |> squish() == "Body text"
      assert attr(doc, "[role=dialog]", "aria-modal") == ["true"]
      assert attr(doc, "[role=dialog]", "aria-labelledby") == ["m1-title"]
      assert attr(doc, "button[aria-label=close]", "type") == ["button"]
    end

    test "show opens it on mount, otherwise it stays closed until commanded" do
      shown = render(&CC.modal/1, id: "m1", show: true, inner_block: slot_text("x"))
      closed = render(&CC.modal/1, id: "m1", inner_block: slot_text("x"))

      assert [mounted] = attr(shown, "#m1", "phx-mounted")
      assert mounted =~ "#m1-container"
      assert attr(closed, "#m1", "phx-mounted") == []
    end

    test "on_cancel is wired to Escape, click-away and the close button" do
      doc =
        render(&CC.modal/1,
          id: "m1",
          on_cancel: JS.push("close_it"),
          inner_block: slot_text("x")
        )

      [cancel] = attr(doc, "#m1", "data-cancel")
      assert cancel =~ "close_it"
      assert attr(doc, "#m1-container", "phx-key") == ["escape"]
      assert attr(doc, "#m1-container", "phx-click-away") |> hd() =~ "data-cancel"
      assert attr(doc, "#m1-container", "phx-window-keydown") |> hd() =~ "data-cancel"
      assert attr(doc, "button[aria-label=close]", "phx-click") |> hd() =~ "data-cancel"
      # removing the modal runs the hide transitions
      assert attr(doc, "#m1", "phx-remove") |> hd() =~ "#m1-bg"
    end
  end

  describe "JS commands" do
    test "show/1 and hide/1 target the selector with a transition" do
      assert %JS{ops: [["show", %{to: "#x", time: 300, transition: _}]]} = CC.show("#x")
      assert %JS{ops: [["hide", %{to: "#x", time: 200, transition: _}]]} = CC.hide("#x")
    end

    test "show/2 and hide/2 append to an existing command" do
      js = CC.hide(CC.show(JS.push("first"), "#x"), "#y")
      assert [["push", _], ["show", %{to: "#x"}], ["hide", %{to: "#y"}]] = js.ops
    end

    test "show_modal/hide_modal address the backdrop, the container and the dialog" do
      shown = CC.show_modal("m9").ops |> Enum.map(fn [op, args] -> {op, args[:to]} end)
      assert {"show", "#m9"} in shown
      assert {"show", "#m9-bg"} in shown
      assert {"show", "#m9-container"} in shown
      assert {"focus_first", "#m9-content"} in shown

      hidden = CC.hide_modal("m9").ops |> Enum.map(fn [op, args] -> {op, args[:to]} end)
      assert {"hide", "#m9-bg"} in hidden
      assert {"hide", "#m9-container"} in hidden
      assert {"hide", "#m9"} in hidden
    end
  end

  describe "time_ago/1" do
    defp ago(seconds), do: CC.time_ago(DateTime.add(DateTime.utc_now(), -seconds, :second))

    test "never, just now, minutes, hours, days, months" do
      assert CC.time_ago(nil) == "never"
      assert ago(5) == "just now"
      # 330 s = 5 min 30 s
      assert ago(330) == "5 min ago"
      # 3 h 10 s
      assert ago(3 * 3600 + 10) == "3 hours ago"
      # 2 days 10 s
      assert ago(2 * 86_400 + 10) == "2 days ago"
      # 65 days = 2 x 30 days + 5 days
      assert ago(65 * 86_400) == "2 months ago"
    end

    test "boundaries: 59 s is just now, 29 days is still days, 30 days is a month" do
      assert ago(59) == "just now"
      assert ago(60 + 1) == "1 min ago"
      assert ago(29 * 86_400) == "29 days ago"
      assert ago(30 * 86_400 + 5) == "1 months ago"
    end
  end

  describe "project_status_class/1" do
    test "each status has its own colour, anything else is neutral" do
      assert CC.project_status_class("active") == "bg-success/10 text-success"
      assert CC.project_status_class("completed") == "bg-info/10 text-info"
      assert CC.project_status_class("archived") == "bg-base-200 text-base-content"
      assert CC.project_status_class("whatever") == "bg-base-200 text-base-content"
      assert CC.project_status_class(nil) == "bg-base-200 text-base-content"
    end
  end

  describe "translate_error/1" do
    test "interpolates options into the message" do
      assert CC.translate_error({"can't be blank", []}) == "can't be blank"

      assert CC.translate_error({"is too long, max %{max}", [max: 5]}) ==
               "is too long, max 5"
    end

    test "a count option goes through the plural lookup and is interpolated" do
      assert CC.translate_error({"should be %{count} item(s)", [count: 1]}) ==
               "should be 1 item(s)"
    end
  end
end
