defmodule Estimate.CRM.Customer do
  @moduledoc "Ecto schema for a customer of an organization, with its key, country, website and default currency."

  use Estimate.Schema
  import Ecto.Changeset
  import Estimate.ChangesetHelpers, only: [normalize_code: 2, validate_name: 2]

  schema "customers" do
    field :key, :string
    field :name, :string
    field :country, :string
    field :website_url, :string
    field :description, :string
    field :project_count, :integer, virtual: true

    belongs_to :organization, Estimate.Accounts.Organization
    belongs_to :default_currency, Estimate.Accounts.Currency
    has_many :projects, Estimate.Portfolio.Project

    timestamps()
  end

  def changeset(customer, attrs) do
    customer
    |> cast(attrs, [
      :key,
      :name,
      :country,
      :website_url,
      :description,
      :default_currency_id
    ])
    |> normalize_code(:key)
    |> normalize_code(:country)
    |> validate_required([:key])
    |> validate_name(200)
    |> validate_length(:key, min: 2, max: 20, count: :codepoints)
    |> Estimate.ChangesetHelpers.validate_column_length([:website_url])
    |> validate_format(:country, ~r/^[A-Z]{2}$/,
      message: "must be 2-letter ISO code (e.g., US, DE)"
    )
    |> validate_format(:website_url, ~r/^https?:\/\//,
      message: "must start with http:// or https://"
    )
    |> foreign_key_constraint(:default_currency_id)
    |> unique_constraint([:organization_id, :key], error_key: :key)
  end
end
