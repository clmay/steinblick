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
end
