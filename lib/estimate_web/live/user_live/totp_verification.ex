defmodule EstimateWeb.UserLive.TotpVerification do
  use EstimateWeb, :live_view

  @impl true
  def render(assigns) do
    ~H"""
    <div class="w-full">
      <.auth_header title="Two-Factor Authentication">
        <:subtitle>Enter the code from your authenticator app</:subtitle>
      </.auth_header>

      <%!--
        Both forms are always rendered; switching only hides one panel. A form whose id changed
        would be inserted as a new node and its skipped <.auth_submit> placeholder never matched
        to the old button, leaving no Verify button ([B38]). phx-update="ignore" keeps a typed
        code from being wiped by a re-render (these are plain POST forms, not LiveView forms).

        The switch is client-only and holds no server state: each button's commands are absolute
        (hide this panel, show the other, focus its input), so a double click, a reconnect or a
        remount cannot leave the visible panel out of step with anything. The server always
        renders the initial state (code panel visible, backup panel hidden).
      --%>
      <div id="totp-code-panel">
        <form
          action={~p"/users/two-factor/verify"}
          method="post"
          class="space-y-4"
          id="totp_form"
          phx-update="ignore"
        >
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <.auth_input
            name="code"
            type="text"
            placeholder="000000"
            class="text-center font-mono text-lg tracking-[0.5em]"
            maxlength="6"
            inputmode="numeric"
            autocomplete="one-time-code"
            autofocus
          />
          <.auth_submit>Verify</.auth_submit>
        </form>

        <div class="mt-6 text-center">
          <button
            id="totp-use-backup"
            type="button"
            phx-click={show_panel("#totp-code-panel", "#totp-backup-panel", "#totp_form_backup")}
            class="text-sm text-base-content/60 hover:text-base-content transition-colors"
          >
            Use a backup code
          </button>
        </div>
      </div>

      <div id="totp-backup-panel" class="hidden">
        <form
          action={~p"/users/two-factor/verify"}
          method="post"
          class="space-y-4"
          id="totp_form_backup"
          phx-update="ignore"
        >
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <.auth_input
            name="code"
            type="text"
            placeholder="Backup code"
            class="font-mono"
            autocomplete="one-time-code"
          />
          <.auth_submit>Verify</.auth_submit>
        </form>

        <div class="mt-6 text-center">
          <button
            id="totp-use-code"
            type="button"
            phx-click={show_panel("#totp-backup-panel", "#totp-code-panel", "#totp_form")}
            class="text-sm text-base-content/60 hover:text-base-content transition-colors"
          >
            Use authenticator code
          </button>
        </div>
      </div>

      <p class="mt-8 text-center">
        <.link
          navigate={~p"/users/log_in"}
          class="text-sm text-base-content/60 hover:text-base-content"
        >
          Back to login
        </.link>
      </p>
    </div>
    """
  end

  # Absolute commands: hide `from`, show `to`, then focus the code input of `form` (the panel
  # is already visible when the focus runs; a hidden input cannot take focus).
  defp show_panel(from, to, form) do
    JS.add_class("hidden", to: from)
    |> JS.remove_class("hidden", to: to)
    |> JS.focus(to: form <> " input[name=code]")
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Two-Factor Authentication")}
  end
end
