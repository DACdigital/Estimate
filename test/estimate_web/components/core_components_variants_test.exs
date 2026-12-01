defmodule EstimateWeb.CoreComponentsVariantsTest do
  # The shared components no page renders yet but the project rules mandate for new
  # forms: button/1, table/1, list/1, translate_errors/2 and the input/1 types hidden,
  # checkbox, select and textarea (plus error rendering for a plain text input).
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias EstimateWeb.CoreComponents, as: CC
  alias Phoenix.LiveView.{JS, LiveStream}

  defp render(component, assigns) do
    component |> render_component(assigns) |> LazyHTML.from_fragment()
  end

  # `value` has no default in input/1; the call site always supplies it via a field or literal.
  defp inp(assigns), do: render(&CC.input/1, Keyword.put_new(assigns, :value, nil))

  defp texts(doc, selector),
    do: doc |> one(selector) |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

  defp one(doc, selector), do: LazyHTML.query(doc, selector)
  defp count(doc, selector), do: doc |> one(selector) |> Enum.count()
  defp attr(doc, selector, name), do: doc |> one(selector) |> LazyHTML.attribute(name)
  defp text(doc, selector), do: doc |> one(selector) |> LazyHTML.text() |> String.trim()
  defp slot_fn(fun), do: [%{__slot__: :inner_block, inner_block: fn _, arg -> fun.(arg) end}]

  defp col(label, fun),
    do: %{__slot__: :col, label: label, inner_block: fn _, arg -> fun.(arg) end}

  describe "input/1 type hidden" do
    test "renders only the hidden input with its id, name and value" do
      doc = inp(type: "hidden", id: "token", name: "user[token]", value: "abc")

      assert attr(doc, "input", "type") == ["hidden"]
      assert attr(doc, "input", "id") == ["token"]
      assert attr(doc, "input", "name") == ["user[token]"]
      assert attr(doc, "input", "value") == ["abc"]
      assert count(doc, ".fieldset") == 0
    end
  end

  describe "input/1 type checkbox" do
    test "sends a hidden false and a checkbox with value true, labelled" do
      doc = inp(type: "checkbox", id: "agree", name: "agree", label: "I agree")

      assert attr(doc, "input[type=hidden]", "name") == ["agree"]
      assert attr(doc, "input[type=hidden]", "value") == ["false"]
      assert attr(doc, "input[type=checkbox]", "id") == ["agree"]
      assert attr(doc, "input[type=checkbox]", "value") == ["true"]
      assert text(doc, "span.label") == "I agree"
      assert attr(doc, "input[type=checkbox]", "class") == ["checkbox checkbox-sm"]
    end

    test "is checked for a truthy value and unchecked for a falsy one" do
      checked = inp(type: "checkbox", name: "a", value: true)
      unchecked = inp(type: "checkbox", name: "a", value: false)

      assert count(checked, "input[type=checkbox][checked]") == 1
      assert count(unchecked, "input[type=checkbox][checked]") == 0
    end

    test "an explicit checked flag wins over the value" do
      doc = inp(type: "checkbox", name: "a", value: false, checked: true)
      assert count(doc, "input[type=checkbox][checked]") == 1
    end

    test "disabled applies to the hidden false input as well, so a disabled box posts nothing" do
      doc = inp(type: "checkbox", name: "a", disabled: true)

      assert count(doc, "input[type=hidden][disabled]") == 1
      assert count(doc, "input[type=checkbox][disabled]") == 1
    end

    test "renders one message per error and a custom class replaces the default" do
      doc =
        inp(
          type: "checkbox",
          name: "a",
          errors: ["must be accepted", "is required"],
          class: "my-box"
        )

      assert doc |> one("p.text-error") |> LazyHTML.text() =~ "must be accepted"
      assert doc |> one("p.text-error") |> LazyHTML.text() =~ "is required"
      assert count(doc, "p.text-error") == 2
      assert attr(doc, "input[type=checkbox]", "class") == ["my-box"]
    end
  end

  describe "input/1 type select" do
    @options [{"Admin", "admin"}, {"User", "user"}, {"Guest", "guest"}]

    test "renders every option, the label, and marks the value selected" do
      doc =
        inp(
          type: "select",
          id: "role",
          name: "role",
          label: "Role",
          options: @options,
          value: "user"
        )

      assert text(doc, "span.label") == "Role"
      assert attr(doc, "select", "name") == ["role"]
      assert doc |> one("option") |> LazyHTML.attribute("value") == ["admin", "user", "guest"]
      assert attr(doc, "option[selected]", "value") == ["user"]
      assert count(doc, "option[selected]") == 1
    end

    test "a prompt adds an empty first option; without it there is none" do
      with_prompt =
        inp(type: "select", name: "r", options: @options, prompt: "Pick")

      without = inp(type: "select", name: "r", options: @options)

      assert attr(with_prompt, "option", "value") |> List.first() == ""
      assert text(with_prompt, "option") =~ "Pick"
      assert count(with_prompt, "option") == 4
      assert count(without, "option") == 3
    end

    test "multiple sets the attribute; single does not" do
      multi = inp(type: "select", name: "r", options: @options, multiple: true)
      single = inp(type: "select", name: "r", options: @options)

      assert count(multi, "select[multiple]") == 1
      assert count(single, "select[multiple]") == 0
    end

    test "errors switch to the error class and are listed; error_class overrides it" do
      default = inp(type: "select", name: "r", options: @options, errors: ["bad"])

      custom =
        inp(
          type: "select",
          name: "r",
          options: @options,
          errors: ["bad"],
          error_class: "oops"
        )

      assert attr(default, "select", "class") == ["w-full select select-error"]
      assert attr(custom, "select", "class") == ["w-full select oops"]
      assert text(default, "p.text-error") == "bad"
    end
  end

  describe "input/1 type textarea" do
    test "renders the value as content with the label and default class" do
      doc =
        inp(
          type: "textarea",
          id: "bio",
          name: "bio",
          label: "Bio",
          value: "line one\nline two"
        )

      assert text(doc, "span.label") == "Bio"
      assert attr(doc, "textarea", "id") == ["bio"]
      assert attr(doc, "textarea", "name") == ["bio"]
      assert attr(doc, "textarea", "class") == ["w-full textarea"]
      assert text(doc, "textarea") =~ "line one\nline two"
    end

    test "escapes markup in the value" do
      doc = inp(type: "textarea", name: "b", value: "</textarea><b>x</b>")

      assert count(doc, "textarea b") == 0
      assert text(doc, "textarea") =~ "</textarea><b>x</b>"
    end

    test "errors add the error class and one message each" do
      doc =
        inp(type: "textarea", name: "b", errors: ["too short", "is invalid"])

      assert attr(doc, "textarea", "class") == ["w-full textarea textarea-error"]
      assert count(doc, "p.text-error") == 2
    end
  end

  describe "input/1 type text with errors" do
    test "adds the error class and renders each error" do
      doc = inp(name: "n", errors: ["a", "b", "c"])

      assert attr(doc, "input", "class") == ["w-full input input-error"]
      assert count(doc, "p.text-error") == 3
    end
  end

  describe "button/1" do
    test "defaults to a soft primary <button> with its slot content" do
      doc = render(&CC.button/1, inner_block: slot_fn(fn _ -> "Send!" end))

      assert text(doc, "button") == "Send!"
      assert attr(doc, "button", "class") == ["btn btn-primary btn-soft"]
      assert count(doc, "a") == 0
    end

    test "variant primary is solid" do
      doc = render(&CC.button/1, variant: "primary", inner_block: slot_fn(fn _ -> "Go" end))
      assert attr(doc, "button", "class") == ["btn btn-primary"]
    end

    test "a custom class replaces the default classes" do
      doc = render(&CC.button/1, class: "mine", inner_block: slot_fn(fn _ -> "Go" end))
      assert attr(doc, "button", "class") == ["mine"]
    end

    test "global attributes such as disabled, name and value reach the element" do
      doc =
        render(&CC.button/1,
          disabled: true,
          name: "action",
          value: "save",
          inner_block: slot_fn(fn _ -> "Go" end)
        )

      assert count(doc, "button[disabled]") == 1
      assert attr(doc, "button", "name") == ["action"]
      assert attr(doc, "button", "value") == ["save"]
    end

    test "navigate renders a live-navigation link" do
      doc = render(&CC.button/1, navigate: "/home", inner_block: slot_fn(fn _ -> "Home" end))

      assert attr(doc, "a", "href") == ["/home"]
      assert attr(doc, "a", "data-phx-link") == ["redirect"]
      assert count(doc, "button") == 0
    end

    test "patch renders a live-patch link" do
      doc = render(&CC.button/1, patch: "/home?tab=2", inner_block: slot_fn(fn _ -> "Tab" end))

      assert attr(doc, "a", "href") == ["/home?tab=2"]
      assert attr(doc, "a", "data-phx-link") == ["patch"]
    end

    test "href renders a plain link without live navigation" do
      doc = render(&CC.button/1, href: "/out", inner_block: slot_fn(fn _ -> "Out" end))

      assert attr(doc, "a", "href") == ["/out"]
      assert attr(doc, "a", "data-phx-link") == []
      assert attr(doc, "a", "class") == ["btn btn-primary btn-soft"]
    end
  end

  describe "table/1" do
    defp users, do: [%{id: 1, name: "Ada"}, %{id: 2, name: "Bob"}]

    test "renders a header per column and a cell per column and row" do
      doc =
        render(&CC.table/1,
          id: "users",
          rows: users(),
          col: [col("Id", & &1.id), col("Name", & &1.name)],
          action: []
        )

      assert texts(doc, "th") == ["Id", "Name"]
      assert count(doc, "tbody#users tr") == 2

      assert doc |> one("tbody td") |> LazyHTML.text() |> String.split() == [
               "1",
               "Ada",
               "2",
               "Bob"
             ]

      assert attr(doc, "tbody", "phx-update") == []
    end

    test "row_id gives each row its DOM id" do
      doc =
        render(&CC.table/1,
          id: "users",
          rows: users(),
          row_id: &"user-#{&1.id}",
          col: [col("Name", & &1.name)],
          action: []
        )

      assert attr(doc, "tbody tr", "id") == ["user-1", "user-2"]
    end

    test "row_click makes cells clickable with the row's JS command" do
      doc =
        render(&CC.table/1,
          id: "users",
          rows: users(),
          row_click: &JS.push("pick", value: %{id: &1.id}),
          col: [col("Name", & &1.name)],
          action: []
        )

      assert count(doc, "td.hover\\:cursor-pointer") == 2
      [first | _] = attr(doc, "td", "phx-click")
      assert first =~ "pick"
      assert first =~ ~s("id":1)
    end

    test "without row_click the cells carry no click binding" do
      doc =
        render(&CC.table/1,
          id: "users",
          rows: users(),
          col: [col("Name", & &1.name)],
          action: []
        )

      assert attr(doc, "td", "phx-click") == []
    end

    test "an action slot adds a header with screen-reader text and one cell per row" do
      doc =
        render(&CC.table/1,
          id: "users",
          rows: users(),
          col: [col("Name", & &1.name)],
          action: [
            %{__slot__: :action, inner_block: fn _, row -> "Edit #{row.name}" end},
            %{__slot__: :action, inner_block: fn _, row -> "Del #{row.name}" end}
          ]
        )

      assert count(doc, "th") == 2
      assert text(doc, "th span.sr-only") == "Actions"

      cells =
        doc
        |> one("td.w-0")
        |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))

      assert cells == ["Edit Ada Del Ada", "Edit Bob Del Bob"]

      assert count(doc, "td.w-0") == 2
    end

    test "row_item maps each row before the slots see it" do
      doc =
        render(&CC.table/1,
          id: "users",
          rows: users(),
          row_item: &String.upcase(&1.name),
          col: [col("Name", & &1)],
          action: []
        )

      assert texts(doc, "tbody td") == ["ADA", "BOB"]
    end

    test "a stream is rendered as phx-update=stream with the stream's DOM ids" do
      # Built directly: stream/4 needs a mounted socket, the table only needs the struct.
      stream =
        :users
        |> LiveStream.new(0, users(), [])
        |> LiveStream.mark_consumable()

      doc =
        render(&CC.table/1,
          id: "users",
          rows: stream,
          col: [col("Name", fn {_id, user} -> user.name end)],
          action: []
        )

      assert attr(doc, "tbody", "phx-update") == ["stream"]
      assert attr(doc, "tbody tr", "id") == ["users-1", "users-2"]
      assert texts(doc, "tbody td") == ["Ada", "Bob"]
    end
  end

  describe "list/1" do
    test "renders each item's title with its content, in order" do
      doc =
        render(&CC.list/1,
          item: [
            %{__slot__: :item, title: "Title", inner_block: fn _, _ -> "Hello" end},
            %{__slot__: :item, title: "Views", inner_block: fn _, _ -> "42" end}
          ]
        )

      assert count(doc, "ul.list li.list-row") == 2

      assert doc |> one("li .font-bold") |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim())) ==
               ["Title", "Views"]

      assert doc
             |> one("li .list-col-grow > div:last-child")
             |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim())) == ["Hello", "42"]
    end
  end

  describe "translate_errors/2" do
    test "returns only the messages of the asked field, interpolated" do
      errors = [
        name: {"can't be blank", []},
        email: {"has invalid format", []},
        name: {"should be at most %{max} character(s)", [max: 5]}
      ]

      assert CC.translate_errors(errors, :name) ==
               ["can't be blank", "should be at most 5 character(s)"]

      assert CC.translate_errors(errors, :email) == ["has invalid format"]
      assert CC.translate_errors(errors, :other) == []
    end

    test "a count option selects the plural form" do
      errors = [age: {"should be at least %{count} character(s)", [count: 3]}]
      assert CC.translate_errors(errors, :age) == ["should be at least 3 character(s)"]
    end
  end
end
