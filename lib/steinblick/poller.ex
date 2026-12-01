defmodule Steinblick.Poller do
  @moduledoc """
  Polls one source, as politely as its robots.txt asks.

  Each poll archives what it found, and says how long to wait before the
  next one. Its state carries the site's robots.txt, which is reused for a
  day.
  """

  alias Steinblick.{Archive, HTTP, Robots}

  @agent "steinblick"
  @floor_ms 60_000
  @robots_max_age_ms 24 * 60 * 60 * 1000

  defstruct [:robots, :robots_fetched_at, :source]

  @type t() :: %__MODULE__{
          robots: RobotsTxt.t() | nil,
          robots_fetched_at: integer() | nil,
          source: module()
        }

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

  @doc """
  Returns the state for polling `source`, a `Steinblick.Source`, before its
  first poll.
  """
  @spec new(module()) :: t()
  def new(source), do: %__MODULE__{source: source}

  @doc """
  Polls the source once and archives what it found.

  Fetches robots.txt first if the state has none from the last day, and
  skips the tap page if robots.txt disallows it or can't be reached. A page
  with no taps, or one that won't parse, is archived as a failure along with
  the page.

  Returns how many milliseconds to wait before the next poll, with the new
  state. That's the crawl delay, or longer if the server asked for longer
  with `Retry-After`.
  """
  @spec poll(t()) :: {pos_integer(), t()}
  def poll(%__MODULE__{} = state) do
    case with_robots(state) do
      {:ok, state} ->
        {poll_page(state), state}

      {:error, reason} ->
        record_failure(state.source, {:robots_txt, reason})
        {wait(nil, reason), %{state | robots: nil, robots_fetched_at: nil}}
    end
  end

  defp archive_page(source, html) do
    case parse(source, html) do
      {:ok, []} -> record_failure(source, :no_taps, html)
      {:ok, taps} -> {:ok, _check} = Archive.record_success(source.id(), html, taps)
      {:error, message} -> record_failure(source, {:unparsable, message}, html)
    end
  end

  defp fresh?(%__MODULE__{robots: nil}), do: false

  defp fresh?(%__MODULE__{robots_fetched_at: fetched_at}),
    do: now() - fetched_at < @robots_max_age_ms

  defp now, do: System.monotonic_time(:millisecond)

  defp parse(source, html) do
    {:ok, source.parse(html)}
  rescue
    exception -> {:error, Exception.message(exception)}
  end

  defp poll_page(%__MODULE__{robots: robots, source: source}) do
    url = source.url()

    if RobotsTxt.allowed?(robots, @agent, url) do
      case HTTP.get(url) do
        {:ok, html} ->
          archive_page(source, html)
          delay(robots)

        {:error, reason} ->
          record_failure(source, reason)
          wait(robots, reason)
      end
    else
      record_failure(source, :disallowed)
      delay(robots)
    end
  end

  defp record_failure(source, reason, html \\ nil) do
    {:ok, _check} = Archive.record_failure(source.id(), reason, html)
  end

  defp wait(robots, reason) do
    base = if robots, do: delay(robots), else: @floor_ms

    case reason do
      {:status, _status, seconds} when is_integer(seconds) -> max(seconds * 1000, base)
      _ -> base
    end
  end

  defp with_robots(%__MODULE__{} = state) do
    if fresh?(state) do
      {:ok, state}
    else
      with {:ok, robots} <- Robots.fetch(state.source.url()) do
        {:ok, %{state | robots: robots, robots_fetched_at: now()}}
      end
    end
  end
end
