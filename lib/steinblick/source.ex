defmodule Steinblick.Source do
  @moduledoc """
  A venue whose tap list Steinblick polls. A source names itself, says where
  its tap list lives, and reads that page; fetching, robots.txt and archiving
  are shared by every source.
  """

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
  Returns the public address of the tap list page.
  """
  @callback taplist_url() :: String.t()
end
