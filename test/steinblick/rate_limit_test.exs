defmodule Steinblick.RateLimitTest do
  use Steinblick.DataCase

  alias Steinblick.RateLimit
  alias Steinblick.RateLimit.Slot

  describe "claim/2" do
    test "grants a site's first request" do
      assert RateLimit.claim("example.com", 60_000) == :ok
    end

    test "refuses another request until the delay is up, saying how long to wait" do
      :ok = RateLimit.claim("example.com", 60_000)

      assert {:wait, wait_ms} = RateLimit.claim("example.com", 60_000)
      assert wait_ms in 59_000..60_000
    end

    test "grants a request once the delay is up" do
      Repo.insert!(%Slot{host: "example.com", next_at: DateTime.add(DateTime.utc_now(), -1)})

      assert RateLimit.claim("example.com", 60_000) == :ok
    end

    test "keeps each site's delay apart" do
      :ok = RateLimit.claim("example.com", 60_000)

      assert RateLimit.claim("example.org", 60_000) == :ok
    end

    test "returns the error, granting nothing, when the database fails" do
      Repo.query!("DROP TABLE request_slots")

      assert {:error, %Exqlite.Error{}} = RateLimit.claim("example.com", 60_000)
    end
  end

  describe "defer/2" do
    test "holds a site's next request back for longer" do
      :ok = RateLimit.claim("example.com", 60_000)

      assert RateLimit.defer("example.com", 300_000) == :ok
      assert {:wait, wait_ms} = RateLimit.claim("example.com", 60_000)
      assert wait_ms in 299_000..300_000
    end

    test "never brings a site's next request forward" do
      :ok = RateLimit.claim("example.com", 300_000)

      assert RateLimit.defer("example.com", 60_000) == :ok
      assert {:wait, wait_ms} = RateLimit.claim("example.com", 60_000)
      assert wait_ms in 299_000..300_000
    end

    test "holds back a site that has never been claimed" do
      assert RateLimit.defer("example.com", 300_000) == :ok
      assert {:wait, wait_ms} = RateLimit.claim("example.com", 60_000)
      assert wait_ms in 299_000..300_000
    end

    test "returns the error when the database fails" do
      Repo.query!("DROP TABLE request_slots")

      assert {:error, %Exqlite.Error{}} = RateLimit.defer("example.com", 300_000)
    end
  end

  describe "set_delay/2" do
    test "holds the next request back for the site's delay" do
      assert RateLimit.set_delay("example.com", 300_000) == :ok

      assert {:wait, wait_ms} = RateLimit.claim("example.com", 60_000)
      assert wait_ms in 299_000..300_000
    end

    test "makes every later claim hold the slot for at least the site's delay" do
      :ok = RateLimit.set_delay("example.com", 300_000)
      expire_slot("example.com")

      assert RateLimit.claim("example.com", 60_000) == :ok
      assert {:wait, wait_ms} = RateLimit.claim("example.com", 60_000)
      assert wait_ms in 299_000..300_000
    end

    test "lets a claim hold the slot for longer than the site's delay" do
      :ok = RateLimit.set_delay("example.com", 60_000)
      expire_slot("example.com")

      assert RateLimit.claim("example.com", 300_000) == :ok
      assert {:wait, wait_ms} = RateLimit.claim("example.com", 0)
      assert wait_ms in 299_000..300_000
    end

    test "returns the error when the database fails" do
      Repo.query!("DROP TABLE request_slots")

      assert {:error, %Exqlite.Error{}} = RateLimit.set_delay("example.com", 300_000)
    end
  end

  describe "timestamps" do
    test "stamp when a site's row was first written" do
      :ok = RateLimit.claim("example.com", 60_000)

      slot = Repo.get_by!(Slot, host: "example.com")
      assert slot.inserted_at == slot.updated_at
    end

    test "move only the last-updated time when a claim, defer or set_delay writes the row" do
      :ok = RateLimit.claim("example.com", 60_000)

      for write <- [
            fn -> RateLimit.defer("example.com", 300_000) end,
            fn -> RateLimit.set_delay("example.com", 300_000) end,
            fn ->
              expire_slot("example.com")
              RateLimit.claim("example.com", 60_000)
            end
          ] do
        yesterday = backdate("example.com")
        :ok = write.()

        slot = Repo.get_by!(Slot, host: "example.com")
        assert slot.inserted_at == yesterday
        assert DateTime.compare(slot.updated_at, yesterday) == :gt
      end
    end

    test "stay as they were when a claim is refused, since it writes nothing" do
      :ok = RateLimit.claim("example.com", 60_000)
      yesterday = backdate("example.com")

      assert {:wait, _wait_ms} = RateLimit.claim("example.com", 60_000)
      assert Repo.get_by!(Slot, host: "example.com").updated_at == yesterday
    end
  end

  # Sets both timestamps a day back, so a later write shows up.
  defp backdate(host) do
    yesterday = DateTime.add(DateTime.utc_now(), -1, :day)

    Slot
    |> where(host: ^host)
    |> Repo.update_all(set: [inserted_at: yesterday, updated_at: yesterday])

    yesterday
  end

  defp expire_slot(host) do
    Slot
    |> where(host: ^host)
    |> Repo.update_all(set: [next_at: DateTime.add(DateTime.utc_now(), -1)])
  end
end
