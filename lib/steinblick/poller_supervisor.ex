defmodule Steinblick.PollerSupervisor do
  @moduledoc """
  Runs a `Steinblick.Poller` for each source, restarting any that crash.
  """

  use Supervisor

  @doc """
  Starts the supervisor, with a poller for each of `sources`.
  """
  @spec start_link([module()]) :: Supervisor.on_start()
  def start_link(sources), do: Supervisor.start_link(__MODULE__, sources, name: __MODULE__)

  @impl Supervisor
  def init(sources) do
    sources
    |> Enum.map(&{Steinblick.Poller, &1})
    |> Supervisor.init(strategy: :one_for_one)
  end
end
