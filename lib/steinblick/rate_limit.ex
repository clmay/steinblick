defmodule Steinblick.RateLimit do
  @moduledoc """
  Keeps requests to each site at least a delay apart, even across crashes
  and restarts, by recording in the database the earliest time the next one
  may start.

  Claim a site's slot before sending it anything. Anything that fails, the
  database included, leaves the slot unclaimed, so no request goes out.
  """

  import Ecto.Query

  alias Steinblick.RateLimit.Slot
  alias Steinblick.Repo

  @free ~U[1970-01-01 00:00:00.000000Z]

  @doc """
  Claims a request to `host` starting at `now`, and holds the next one back
  until `delay_ms` milliseconds after `now`, or the site's own delay (see
  `set_delay/2`) if that's longer.

  Returns `:ok` if the request may start now, `{:wait, ms}` if the slot is
  still held, and `{:error, exception}` if the database fails, in which case
  nothing may be sent.
  """
  @spec claim(String.t(), non_neg_integer(), DateTime.t()) ::
          :ok | {:wait, pos_integer()} | {:error, Exception.t()}
  def claim(host, delay_ms, now \\ DateTime.utc_now()) do
    now = usec(now)
    next_at = DateTime.add(now, max(delay_ms, site_delay_ms(host)), :millisecond)

    # One statement, so two claims can never both be granted: it writes the
    # new slot only if the site has none, or the one it has is up.
    {granted, _rows} =
      Repo.insert_all(Slot, [new_row(host, next_at)],
        conflict_target: :host,
        on_conflict:
          from(s in Slot,
            where: s.next_at <= ^now,
            update: [set: [next_at: ^next_at, updated_at: ^DateTime.utc_now()]]
          )
      )

    if granted == 1, do: :ok, else: {:wait, wait_ms(host, now)}
  rescue
    exception -> {:error, exception}
  end

  @doc """
  Holds the next request to `host` back until at least `until`, such as the
  start of the last request plus the delay its response asked for with
  `Retry-After`. Never brings the next request forward.

  Returns `{:error, exception}` if the database fails.
  """
  @spec hold(String.t(), DateTime.t()) :: :ok | {:error, Exception.t()}
  def hold(host, until) do
    until = usec(until)

    {_count, _rows} =
      Repo.insert_all(Slot, [new_row(host, until)],
        conflict_target: :host,
        on_conflict:
          from(s in Slot,
            where: s.next_at < ^until,
            update: [set: [next_at: ^until, updated_at: ^DateTime.utc_now()]]
          )
      )

    :ok
  rescue
    exception -> {:error, exception}
  end

  @doc """
  Records the delay `host` asks for between requests, such as the crawl delay
  in its robots.txt, so that every later claim holds its slot at least that
  long, even after a restart.

  Returns `{:error, exception}` if the database fails.
  """
  @spec set_delay(String.t(), non_neg_integer()) :: :ok | {:error, Exception.t()}
  def set_delay(host, delay_ms) do
    now = DateTime.utc_now()

    # A site first seen here has no request held back yet.
    {_count, _rows} =
      Repo.insert_all(Slot, [%{new_row(host, @free) | delay_ms: delay_ms}],
        conflict_target: :host,
        on_conflict: [set: [delay_ms: delay_ms, updated_at: now]]
      )

    :ok
  rescue
    exception -> {:error, exception}
  end

  # The column keeps UTC to the microsecond; a time given in any zone, to any
  # precision, is stored as the same instant.
  defp usec(datetime) do
    %DateTime{microsecond: {value, _precision}} = utc = DateTime.shift_zone!(datetime, "Etc/UTC")
    %{utc | microsecond: {value, 6}}
  end

  # insert_all sets no timestamps itself; on a conflict, each write moves only
  # `updated_at`.
  defp new_row(host, next_at) do
    now = DateTime.utc_now()
    %{delay_ms: 0, host: host, inserted_at: now, next_at: next_at, updated_at: now}
  end

  defp site_delay_ms(host) do
    case Slot |> where(host: ^host) |> select([s], s.delay_ms) |> Repo.one() do
      nil -> 0
      delay_ms -> delay_ms
    end
  end

  defp wait_ms(host, now) do
    Slot
    |> where(host: ^host)
    |> select([s], s.next_at)
    |> Repo.one!()
    |> DateTime.diff(now, :millisecond)
    |> max(1)
  end
end
