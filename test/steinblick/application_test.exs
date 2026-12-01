defmodule Steinblick.ApplicationTest do
  use ExUnit.Case, async: true

  test "doesn't poll any real site while testing, even when POLL is set" do
    refute Process.whereis(Steinblick.PollerSupervisor)
  end
end
