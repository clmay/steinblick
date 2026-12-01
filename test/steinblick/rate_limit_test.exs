defmodule Steinblick.RateLimitTest do
  use Steinblick.DataCase

  alias Steinblick.RateLimit
  alias Steinblick.RateLimit.Slot

  @t ~U[2026-11-30 15:00:00Z]

  describe "claim/3" do
    test "grants a site's first request" do
      assert RateLimit.claim("example.com", 60_000, @t) == :ok
    end

    test "refuses another request until the delay from the claim is up, saying how long to wait" do
      :ok = RateLimit.claim("example.com", 60_000, @t)

      assert RateLimit.claim("example.com", 60_000, later(10)) == {:wait, 50_000}
      assert RateLimit.claim("example.com", 60_000, later(59)) == {:wait, 1000}
    end

    test "grants a request once the delay from the claim is up" do
      :ok = RateLimit.claim("example.com", 60_000, @t)

      assert RateLimit.claim("example.com", 60_000, later(60)) == :ok
    end

    test "takes a time in any time zone" do
      pacific = DateTime.shift_zone!(@t, "America/Los_Angeles")

      assert RateLimit.claim("example.com", 60_000, pacific) == :ok
      assert RateLimit.claim("example.com", 60_000, later(59)) == {:wait, 1000}
    end

    test "keeps each site's delay apart" do
      :ok = RateLimit.claim("example.com", 60_000, @t)

      assert RateLimit.claim("example.org", 60_000, @t) == :ok
    end

    test "returns the error, granting nothing, when the database fails" do
      Repo.query!("DROP TABLE request_slots")

      assert {:error, %Exqlite.Error{}} = RateLimit.claim("example.com", 60_000, @t)
    end
  end

  describe "hold/2" do
    test "holds a site's next request back until a later time" do
      :ok = RateLimit.claim("example.com", 60_000, @t)

      assert RateLimit.hold("example.com", later(300)) == :ok
      assert RateLimit.claim("example.com", 60_000, later(299)) == {:wait, 1000}
      assert RateLimit.claim("example.com", 60_000, later(300)) == :ok
    end

    test "takes a time in any time zone" do
      assert RateLimit.hold(
               "example.com",
               DateTime.shift_zone!(later(300), "America/Los_Angeles")
             ) ==
               :ok

      assert RateLimit.claim("example.com", 60_000, later(299)) == {:wait, 1000}
    end

    test "never brings a site's next request forward" do
      :ok = RateLimit.claim("example.com", 300_000, @t)

      assert RateLimit.hold("example.com", later(60)) == :ok
      assert RateLimit.claim("example.com", 60_000, later(60)) == {:wait, 240_000}
    end

    test "holds back a site that has never been claimed" do
      assert RateLimit.hold("example.com", later(300)) == :ok
      assert RateLimit.claim("example.com", 60_000, @t) == {:wait, 300_000}
    end

    test "returns the error when the database fails" do
      Repo.query!("DROP TABLE request_slots")

      assert {:error, %Exqlite.Error{}} = RateLimit.hold("example.com", later(300))
    end
  end

  describe "set_delay/2" do
    test "makes every later claim hold the slot for at least the site's delay" do
      :ok = RateLimit.set_delay("example.com", 300_000)

      assert RateLimit.claim("example.com", 60_000, @t) == :ok
      assert RateLimit.claim("example.com", 60_000, later(60)) == {:wait, 240_000}
    end

    test "lets a claim hold the slot for longer than the site's delay" do
      :ok = RateLimit.set_delay("example.com", 60_000)

      assert RateLimit.claim("example.com", 300_000, @t) == :ok
      assert RateLimit.claim("example.com", 0, later(60)) == {:wait, 240_000}
    end

    test "doesn't move a slot already held" do
      :ok = RateLimit.claim("example.com", 60_000, @t)

      assert RateLimit.set_delay("example.com", 300_000) == :ok
      assert RateLimit.claim("example.com", 0, later(60)) == :ok
    end

    test "returns the error when the database fails" do
      Repo.query!("DROP TABLE request_slots")

      assert {:error, %Exqlite.Error{}} = RateLimit.set_delay("example.com", 300_000)
    end
  end

  describe "timestamps" do
    test "stamp when a site's row was first written" do
      :ok = RateLimit.claim("example.com", 60_000, @t)

      slot = Repo.get_by!(Slot, host: "example.com")
      assert slot.inserted_at == slot.updated_at
    end

    test "move only the last-updated time when a claim, hold or set_delay writes the row" do
      :ok = RateLimit.claim("example.com", 60_000, @t)

      for write <- [
            fn -> RateLimit.hold("example.com", later(300)) end,
            fn -> RateLimit.set_delay("example.com", 300_000) end,
            fn -> RateLimit.claim("example.com", 60_000, later(3600)) end
          ] do
        yesterday = backdate("example.com")
        :ok = write.()

        slot = Repo.get_by!(Slot, host: "example.com")
        assert slot.inserted_at == yesterday
        assert DateTime.compare(slot.updated_at, yesterday) == :gt
      end
    end

    test "stay as they were when a claim is refused, since it writes nothing" do
      :ok = RateLimit.claim("example.com", 60_000, @t)
      yesterday = backdate("example.com")

      assert {:wait, _wait_ms} = RateLimit.claim("example.com", 60_000, later(1))
      assert Repo.get_by!(Slot, host: "example.com").updated_at == yesterday
    end
  end

  defp later(seconds), do: DateTime.add(@t, seconds, :second)

  # Sets both timestamps a day back, so a later write shows up.
  defp backdate(host) do
    yesterday = DateTime.add(DateTime.utc_now(), -1, :day)

    Slot
    |> where(host: ^host)
    |> Repo.update_all(set: [inserted_at: yesterday, updated_at: yesterday])

    yesterday
  end
end
