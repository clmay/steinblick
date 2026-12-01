defmodule Steinblick.PollerTest do
  use ExUnit.Case, async: true

  alias Steinblick.Poller

  describe "delay/1" do
    test "is 60 seconds when the file sets no delay" do
      robots = RobotsTxt.parse("User-agent: *\nDisallow: /private\n")

      assert Poller.delay(robots) == 60_000
    end

    test "is 60 seconds when the file asks for less" do
      robots = RobotsTxt.parse("User-agent: *\nCrawl-delay: 10\n")

      assert Poller.delay(robots) == 60_000
    end

    test "follows the file when it asks for more" do
      robots = RobotsTxt.parse("User-agent: *\nCrawl-delay: 120\n")

      assert Poller.delay(robots) == 120_000
    end

    test "keeps a fractional delay to the millisecond" do
      robots = RobotsTxt.parse("User-agent: *\nCrawl-delay: 90.5\n")

      assert Poller.delay(robots) == 90_500
    end

    test "is 60 seconds when the delay can't be read" do
      robots = RobotsTxt.parse("User-agent: *\nCrawl-delay: abc\n")

      assert Poller.delay(robots) == 60_000
    end

    test "prefers the group for our own agent over the one for every agent" do
      robots =
        RobotsTxt.parse("""
        User-agent: *
        Disallow: /private
        Crawl-delay: 60

        User-agent: Steinblick
        Disallow: /private
        Crawl-delay: 120
        """)

      assert Poller.delay(robots) == 120_000
    end
  end
end
