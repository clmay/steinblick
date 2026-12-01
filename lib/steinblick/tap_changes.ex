defmodule Steinblick.TapChanges do
  @moduledoc """
  Describes how a source's taps changed between two polls, one line per tap,
  for the log.
  """

  @doc """
  Returns a line for each tap of `source` that changed from `before` (as
  stored, or `nil` if there were none) to `taps` (as parsed), in tap order.

  A tap with a new beer gives it in full, and names the one it replaced; one
  with the same beer gives only what changed. A source that doesn't describe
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
  defp change(number, [{_, beer} | _], nil), do: ["Tap #{number}: removed; was #{beer}"]
  defp change(_number, same, same), do: []

  defp change(number, [{_, was} | _] = before, [{_, is} | _] = now) do
    if was == is do
      changed = for {key, text} <- now, text != before[key], do: key

      [
        "Tap #{number}: #{text(Keyword.take(now, changed))}; " <>
          "was #{text(Keyword.take(before, changed))}"
      ]
    else
      ["Tap #{number}: now #{text(now)}; was #{was}"]
    end
  end

  defp text(parts), do: parts |> Keyword.values() |> Enum.reject(&is_nil/1) |> Enum.join(", ")
end
