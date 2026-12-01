defmodule Steinblick.TapChanges do
  @moduledoc """
  Describes how a source's taps changed between two polls, one line per tap,
  for the log.
  """

  @doc """
  Returns a line for each tap of `source` that changed from `before` (as
  stored, or `nil` if there were none) to `taps` (as parsed), in tap order.

  A tap with a new beer names the one it replaced, then gives the new one in
  full; one with the same beer gives only the parts that changed, each as
  `old → new`, naming a part the page doesn't give ("no ABV"). A source that doesn't describe
  its taps (see `c:Steinblick.Source.describe_tap/1`) gets no lines.
  """
  @spec describe(module(), [map()] | nil, [map()]) :: [String.t()]
  def describe(source, before, taps) do
    if Code.ensure_loaded?(source) and function_exported?(source, :describe_tap, 1) do
      before = by_number(source, before || [])
      now = by_number(source, taps |> JSON.encode!() |> JSON.decode!())

      (Map.keys(before) ++ Map.keys(now))
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.flat_map(&change(&1, before[&1], now[&1]))
    else
      []
    end
  end

  defp by_number(source, taps), do: Map.new(taps, &source.describe_tap/1)

  defp change(number, nil, now), do: ["Tap #{number}: added #{text(now)}"]
  defp change(number, [{_, beer} | _], nil), do: ["Tap #{number}: removed #{beer}"]
  defp change(_number, same, same), do: []

  defp change(number, [{_, was} | _] = before, [{_, is} | _] = now) do
    if was == is do
      parts =
        for {key, value} <- now, value != before[key] do
          "#{side(key, before[key])} → #{side(key, value)}"
        end

      ["Tap #{number}: #{Enum.join(parts, "; ")}"]
    else
      ["Tap #{number}: #{was} → #{text(now)}"]
    end
  end

  # A tap in full, leaving out the parts the page doesn't give.
  defp text(parts),
    do: parts |> Keyword.values() |> Enum.reject(&blank?/1) |> Enum.join(", ")

  # One side of a change, naming a part the page doesn't give.
  defp side(key, value), do: if(blank?(value), do: "no #{label(key)}", else: value)

  defp label(:abv), do: "ABV"
  defp label(key), do: Atom.to_string(key)

  defp blank?(value), do: value in [nil, ""]
end
