defmodule Estimate.Repo.Migrations.AddOauthClientIdIndexes do
  use Ecto.Migration

  # FK columns without an index: client deletes and per-client token/code
  # lookups scan the whole table. Plain indexes; the tables are small.
  def change do
    create index(:oauth_codes, [:client_id])
    create index(:oauth_tokens, [:client_id])
  end
end
