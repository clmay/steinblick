defmodule Steinblick.RateLimit do
  @moduledoc """
  Keeps requests to each site at least a delay apart, even across crashes
  and restarts, by recording in the database when the next one may be sent.

  Claim a site's slot before sending it anything. Anything that fails, the
  database included, leaves the slot unclaimed, so no request goes out.
  """

  import Ecto.Query

  alias Steinblick.RateLimit.Slot
  alias Steinblick.Repo

  @doc """
  Claims the next request to `host`, and holds the one after it back for
  `delay_ms` milliseconds.

  Returns `:ok` if a request may be sent now, `{:wait, ms}` if the slot is
  still held, and `{:error, exception}` if the database fails, in which case
  nothing may be sent.
  """
  @spec claim(String.t(), non_neg_integer()) ::
          :ok | {:wait, pos_integer()} | {:error, Exception.t()}
  def claim(host, delay_ms) do
    now = DateTime.utc_now()
    next_at = DateTime.add(now, delay_ms, :millisecond)

    # One statement, so two claims can never both be granted: it writes the
    # new slot only if the site has none, or the one it has is up.
    {granted, _rows} =
      Repo.insert_all(Slot, [%{host: host, next_at: next_at}],
        conflict_target: :host,
        on_conflict: from(s in Slot, where: s.next_at <= ^now, update: [set: [next_at: ^next_at]])
      )

    if granted == 1, do: :ok, else: {:wait, wait_ms(host, now)}
  rescue
    exception -> {:error, exception}
  end

  @doc """
  Holds the next request to `host` back until at least `delay_ms`
  milliseconds from now, such as when the site asks us to wait with
  `Retry-After`. Never brings the next request forward.

  Returns `{:error, exception}` if the database fails.
  """
  @spec defer(String.t(), non_neg_integer()) :: :ok | {:error, Exception.t()}
  def defer(host, delay_ms) do
    next_at = DateTime.add(DateTime.utc_now(), delay_ms, :millisecond)

    {_count, _rows} =
      Repo.insert_all(Slot, [%{host: host, next_at: next_at}],
        conflict_target: :host,
        on_conflict:
          from(s in Slot, where: s.next_at < ^next_at, update: [set: [next_at: ^next_at]])
      )

    :ok
  rescue
    exception -> {:error, exception}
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
