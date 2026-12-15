defmodule Example.PageController do
  use ExampleWeb, :controller

  def show(conn, params) do
    load("example-private-source")
  end

  defp load(value), do: File.read(value)
end
