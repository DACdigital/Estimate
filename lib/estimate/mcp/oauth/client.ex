defmodule Estimate.MCP.OAuth.Client do
  @moduledoc "Ecto schema for an OAuth client registered dynamically by an MCP connector."

  use Estimate.Schema

  import Ecto.Changeset

  alias Estimate.MCP.OAuth.Redirect

  schema "oauth_clients" do
    field :name, :string
    field :redirect_uris, {:array, :string}

    timestamps(type: :utc_datetime)
  end

  def registration_changeset(client, attrs) do
    client
    |> cast(normalize(attrs), [:name, :redirect_uris])
    |> put_default_name()
    |> validate_required([:name, :redirect_uris])
    |> validate_length(:name, max: 100, count: :codepoints)
    |> validate_length(:redirect_uris, min: 1, max: 5)
    |> validate_change(:redirect_uris, fn :redirect_uris, uris ->
      if Enum.all?(uris, &Redirect.valid_for_registration?/1),
        do: [],
        else: [redirect_uris: "must be https or loopback http URIs"]
    end)
    # Column is varchar(255)[] (migration 20260717112041); cap here so an
    # oversized URI is rejected with a 422, not a Postgrex "value too long"
    # crash on insert.
    |> validate_change(:redirect_uris, fn :redirect_uris, uris ->
      if Enum.all?(uris, &(codepoint_length(&1) <= 255)),
        do: [],
        else: [redirect_uris: "URIs must be at most 255 characters"]
    end)
  end

  defp codepoint_length(text), do: text |> String.to_charlist() |> length()

  # DCR (RFC 7591) JSON uses "client_name"; the schema field is :name.
  defp normalize(%{"client_name" => name} = attrs), do: Map.put(attrs, "name", name)
  defp normalize(attrs), do: attrs

  defp put_default_name(changeset) do
    case get_field(changeset, :name) do
      nil -> put_change(changeset, :name, "MCP Client")
      _ -> changeset
    end
  end
end
