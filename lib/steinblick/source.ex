defmodule Steinblick.Source do
  @moduledoc """
  A venue whose tap list Steinblick polls. A source names itself, says where
  its tap list lives, and reads that page; fetching, robots.txt and archiving
  are shared by every source.

  A source can also say when its venue is open, so that it's only polled
  around those hours: it gives `hours_url/0`, the page that lists them (which
  may be its tap list page), `parse_hours/1` to read them, and `time_zone/0`.
  A source that gives none of these is polled at any hour.
  """

  @typedoc """
  Opening and closing times in local time, by weekday as `Date.day_of_week/1`
  counts them (1 is Monday, 7 is Sunday). A day that's missing is closed, and
  a closing time earlier than the opening time is after midnight.
  """
  @type hours() :: %{optional(1..7) => {open :: Time.t(), close :: Time.t()}}

  @doc """
  Returns the name the source's checks and snapshots are archived under.
  It must never change, or the source's history splits in two.
  """
  @callback id() :: String.t()

  @doc """
  Parses the tap list page's HTML into one map per tap, in page order.
  Raises if the page isn't laid out as expected.
  """
  @callback parse(html :: String.t()) :: [map()]

  @doc """
  Describes a tap, as `parse/1` gives it once stored (with string keys), for
  the log: its number, then what's on it and the rest, as labelled text. The
  first part names what's on the tap; a part the page doesn't give is `nil`.
  """
  @callback describe_tap(tap :: map()) :: {term(), keyword(String.t() | nil)}

  @doc """
  Returns the public address of the page that lists the venue's hours of
  operation. If that's the tap list page, the hours come with every poll at no
  extra cost.
  """
  @callback hours_url() :: String.t()

  @doc """
  Reads the venue's hours of operation, in its local time, from the page at
  `hours_url/0`. Returns `:error`, never raising, if it lists none it can read.
  """
  @callback parse_hours(html :: String.t()) :: {:ok, hours()} | :error

  @doc """
  Returns the venue's time zone, such as `"America/Los_Angeles"`.
  """
  @callback time_zone() :: String.t()

  @doc """
  Returns the public address of the tap list page.
  """
  @callback taplist_url() :: String.t()

  @optional_callbacks describe_tap: 1, hours_url: 0, parse_hours: 1, time_zone: 0
end
