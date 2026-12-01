defmodule Steinblick.Poller do
  @moduledoc """
  Polls one source, as politely as its robots.txt asks.
  """

  @agent "steinblick"
  @floor_ms 60_000

  @doc """
  Returns how long to wait between polls, in milliseconds.

  Follows the crawl delay the file sets for our agent, but never polls
  more often than once a minute.
  """
  @spec delay(RobotsTxt.t()) :: pos_integer()
  def delay(robots) do
    case RobotsTxt.crawl_delay(robots, @agent) do
      nil -> @floor_ms
      seconds -> (seconds * 1000) |> round() |> max(@floor_ms)
    end
  end
end
