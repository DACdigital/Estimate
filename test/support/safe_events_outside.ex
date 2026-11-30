defmodule SafeEventsOutside do
  @moduledoc "Test-only non-web module whose function heads reject their argument."

  def handler(_socket, %{"id" => id}), do: id
end
