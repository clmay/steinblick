defmodule Steinblick.TimeZoneTest do
  use ExUnit.Case, async: true

  test "converts to a venue's local time, daylight saving included" do
    assert {:ok, %DateTime{hour: 12, zone_abbr: "PST"}} =
             DateTime.shift_zone(~U[2026-12-01 20:00:00Z], "America/Los_Angeles")

    assert {:ok, %DateTime{hour: 12, zone_abbr: "PDT"}} =
             DateTime.shift_zone(~U[2026-07-01 19:00:00Z], "America/Los_Angeles")
  end
end
