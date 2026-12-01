defmodule Steinblick.PollerTest do
  use Steinblick.DataCase

  # Show a test's log only if it fails.
  @moduletag :capture_log

  alias Steinblick.Archive.Check

  alias Steinblick.{
    HoursOfOperation,
    HoursTestSource,
    HTTP,
    Poller,
    RateLimit,
    SeparateHoursTestSource,
    TestSource
  }

  alias Steinblick.RateLimit.Slot

  import ExUnit.CaptureLog

  @day_ms 24 * 60 * 60 * 1000
  @hour_ms 60 * 60 * 1000
  @monday_hours %{1 => {~T[12:00:00], ~T[22:00:00]}}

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

  describe "poll/1" do
    test "archives the taps it finds and waits the crawl delay" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")

      assert {120_000, _state} = Poller.poll(robots_fetched(TestSource))
      assert %Check{result: :changed, source: "test"} = last_check()
    end

    test "records a page with no taps as a failure, keeping the page" do
      serve(page: "")

      Poller.poll(robots_fetched(TestSource))

      assert %Check{result: :error, error: ":no_taps", html_gz: html_gz} = last_check()
      assert :zlib.gunzip(html_gz) == ""
    end

    test "records a page that won't parse as a failure, keeping the page" do
      serve(page: "<p>garbled</p>")

      Poller.poll(robots_fetched(TestSource))

      assert %Check{result: :error, error: error, html_gz: html_gz} = last_check()
      assert error =~ "unexpected layout"
      assert :zlib.gunzip(html_gz) == "<p>garbled</p>"
    end

    test "records an error status and waits as long as the server asks" do
      serve(page: {503, "300"})

      assert {300_000, _state} = Poller.poll(robots_fetched(TestSource))
      assert %Check{result: :error, error: "{:status, 503, 300}"} = last_check()
    end

    test "never waits less than the crawl delay, whatever the server asks" do
      serve(page: {503, "5"})

      assert {60_000, _state} = Poller.poll(robots_fetched(TestSource))
    end

    test "records a disallowed page without fetching it" do
      serve(robots: "User-agent: *\nDisallow: /taps\n", page: :forbidden)

      assert {60_000, _state} = Poller.poll(robots_fetched(TestSource))
      assert %Check{result: :error, error: ":disallowed"} = last_check()
    end

    test "skips the page and keeps no robots.txt when it can't be reached" do
      serve(robots: {503, nil}, page: :forbidden)

      assert {60_000, state} = Poller.poll(Poller.new(TestSource))
      assert %Check{result: :error, error: "{:robots_txt, {:status, 503, nil}}"} = last_check()
      assert state.robots == nil
    end

    test "fetches robots.txt on its own, then waits the crawl delay before the page" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: :forbidden)

      assert {120_000, _state} = Poller.poll(Poller.new(TestSource))
      assert Repo.aggregate(Check, :count) == 0
      assert {:wait, wait_ms} = RateLimit.claim("example.com", 0)
      assert wait_ms in 119_000..120_000
    end

    test "reuses robots.txt for a day" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")
      state = robots_fetched(TestSource)

      serve(robots: :forbidden, page: "<p>pils</p>")

      assert {120_000, _state} = Poller.poll(state)
      assert %Check{result: :changed} = last_check()
    end

    test "fetches robots.txt again, and only that, once it's a day old" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      stale = %{state | robots_fetched_at: state.robots_fetched_at - @day_ms}

      serve(robots: "User-agent: *\nCrawl-delay: 300\n", page: :forbidden)

      assert {300_000, _state} = Poller.poll(stale)
    end
  end

  describe "poll/1 and the site's request slot" do
    test "makes no request while the site's slot is held" do
      :ok = RateLimit.claim("example.com", 300_000)
      serve(robots: :forbidden, page: :forbidden)

      assert {wait_ms, _state} = Poller.poll(Poller.new(TestSource))
      assert wait_ms in 299_000..300_000
      assert Repo.aggregate(Check, :count) == 0
    end

    test "holds the site's slot for the crawl delay" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")

      Poller.poll(robots_fetched(TestSource))

      assert {:wait, wait_ms} = RateLimit.claim("example.com", 0)
      assert wait_ms in 119_000..120_000
    end

    test "holds the site's slot for as long as the server asks" do
      serve(page: {503, "300"})

      Poller.poll(robots_fetched(TestSource))

      assert {:wait, wait_ms} = RateLimit.claim("example.com", 0)
      assert wait_ms in 299_000..300_000
    end

    test "holds the site's slot for its crawl delay even if the poll then crashes" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")
      state = robots_fetched(TestSource)

      Req.Test.stub(HTTP, fn _conn -> raise "crashed while fetching the tap page" end)

      assert_raise RuntimeError, fn -> Poller.poll(state) end

      assert {:wait, wait_ms} = RateLimit.claim("example.com", 0)
      assert wait_ms in 119_000..120_000
    end

    test "makes no request, and logs why, when the slot can't be claimed" do
      Repo.query!("DROP TABLE request_slots")
      serve(robots: :forbidden, page: :forbidden)

      log =
        capture_log(fn ->
          assert {60_000, _state} = Poller.poll(Poller.new(TestSource))
        end)

      assert log =~ "example.com"
      assert Repo.aggregate(Check, :count) == 0
    end
  end

  describe "poll/2 and hours of operation" do
    # Monday 30 November 2026: open 12:00–22:00 UTC, margins 11:00–12:00 and 22:00–23:00.
    setup do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])
    end

    test "makes no request, and records nothing, while the venue is closed" do
      serve(robots: :forbidden, page: :forbidden)

      assert {wait_ms, _state} =
               Poller.poll(Poller.new(HoursTestSource), ~U[2026-11-30 03:00:00Z])

      assert wait_ms == 8 * @hour_ms
      assert Repo.aggregate(Check, :count) == 0
      assert RateLimit.claim("example.com", 0) == :ok
    end

    test "polls every minute while the venue is open" do
      serve(page: "<p>pils</p>")

      assert {60_000, _state} =
               Poller.poll(
                 robots_fetched(HoursTestSource, ~U[2026-11-30 15:00:00Z]),
                 ~U[2026-11-30 15:00:00Z]
               )

      assert %Check{result: :changed, source: "hours_test"} = last_check()
    end

    test "polls every 10 minutes in the hour before opening" do
      serve(page: "<p>pils</p>")

      assert {wait_ms, _state} =
               Poller.poll(
                 robots_fetched(HoursTestSource, ~U[2026-11-30 11:00:00Z]),
                 ~U[2026-11-30 11:00:00Z]
               )

      assert wait_ms in 599_000..600_000

      assert %Check{result: :changed} = last_check()
    end

    test "comes back at opening time, not after it" do
      serve(page: "<p>pils</p>")

      assert {wait_ms, _state} =
               Poller.poll(
                 robots_fetched(HoursTestSource, ~U[2026-11-30 11:55:00Z]),
                 ~U[2026-11-30 11:55:00Z]
               )

      assert wait_ms in 299_000..300_000
    end

    test "polls every 10 minutes in the hour after closing" do
      serve(page: "<p>pils</p>")

      assert {wait_ms, _state} =
               Poller.poll(
                 robots_fetched(HoursTestSource, ~U[2026-11-30 22:30:00Z]),
                 ~U[2026-11-30 22:30:00Z]
               )

      assert wait_ms in 599_000..600_000
    end

    test "polls on the margin's marks from closing time" do
      serve(page: "<p>pils</p>")
      now = ~U[2026-11-30 22:00:00Z]

      assert {wait_ms, _state} = Poller.poll(robots_fetched(HoursTestSource, now), now)
      assert wait_ms in 599_000..600_000
    end

    test "polls on the margin's last mark, then waits until the next margin" do
      serve(page: "<p>pils</p>")
      now = ~U[2026-11-30 23:00:00Z]

      # Until next Monday's margin, 11am
      assert {wait_ms, _state} = Poller.poll(robots_fetched(HoursTestSource, now), now)
      assert wait_ms == 156 * @hour_ms
      assert %Check{result: :changed} = last_check()
    end

    test "never polls sooner than the crawl delay, even in a margin" do
      serve(robots: "User-agent: *\nCrawl-delay: 900\n", page: "<p>pils</p>")

      assert {900_000, _state} =
               Poller.poll(
                 robots_fetched(HoursTestSource, ~U[2026-11-30 11:55:00Z]),
                 ~U[2026-11-30 11:55:00Z]
               )
    end

    test "keeps to the 10-minute marks, however far past one it polls" do
      serve(page: "<p>pils</p>")
      now = ~U[2026-11-30 11:03:20Z]

      assert {wait_ms, _state} = Poller.poll(robots_fetched(HoursTestSource, now), now)
      assert wait_ms in 399_000..400_000
    end

    test "waits the crawl delay when the next mark is closer than that" do
      serve(page: "<p>pils</p>")
      now = ~U[2026-11-30 11:09:30Z]

      assert {60_000, _state} = Poller.poll(robots_fetched(HoursTestSource, now), now)
    end

    test "after waiting as long as the server asks, goes back to the marks" do
      serve(page: {503, "900"})
      state = robots_fetched(HoursTestSource, ~U[2026-11-30 11:10:00Z])

      assert {900_000, state} = Poller.poll(state, ~U[2026-11-30 11:10:00Z])

      free_slot()
      serve(page: "<p>pils</p>")

      assert {wait_ms, _state} = Poller.poll(state, ~U[2026-11-30 11:25:00Z])
      assert wait_ms in 299_000..300_000
    end

    test "on the last mark, waits until the next margin even after fetching only robots.txt" do
      serve(page: :forbidden)

      # Until next Monday's margin, 11am
      assert {wait_ms, _state} =
               Poller.poll(Poller.new(HoursTestSource), ~U[2026-11-30 23:00:00Z])

      assert wait_ms == 156 * @hour_ms
    end

    test "waits until the next margin when the venue will be closed by the next poll" do
      serve(page: {503, "900"})
      now = ~U[2026-11-30 22:50:00Z]

      # The server asks for 15 minutes, past the margin's end: until next Monday's margin, 11am
      assert {wait_ms, _state} = Poller.poll(robots_fetched(HoursTestSource, now), now)
      assert wait_ms == 156 * @hour_ms + 10 * 60 * 1000
    end

    test "fetches the page the crawl delay after robots.txt, even in a margin" do
      serve(page: :forbidden)

      assert {60_000, _state} =
               Poller.poll(Poller.new(HoursTestSource), ~U[2026-11-30 11:00:00Z])
    end

    test "polls at any hour until the venue's hours are known" do
      Repo.delete_all(HoursOfOperation.Listing)
      serve(page: "<p>pils</p>")

      assert {60_000, _state} =
               Poller.poll(
                 robots_fetched(HoursTestSource, ~U[2026-11-30 03:00:00Z]),
                 ~U[2026-11-30 03:00:00Z]
               )

      assert %Check{result: :changed} = last_check()
    end
  end

  describe "poll/2 reading hours of operation" do
    # Monday 30 November 2026, 3pm UTC: open whichever hours are known.
    @now ~U[2026-11-30 15:00:00Z]

    test "reads the hours from the tap list page when none are known" do
      serve(page: "<p>pils</p><p>open 10:00-20:00</p>")

      Poller.poll(robots_fetched(HoursTestSource, @now), @now)

      assert {:ok, hours, read_at} = HoursOfOperation.latest("hours_test")
      assert hours[1] == {~T[10:00:00], ~T[20:00:00]}
      assert DateTime.compare(read_at, @now) == :eq
    end

    test "doesn't read them again within a day, however often it polls" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, DateTime.add(@now, -23, :hour))
      serve(page: "<p>pils</p><p>open 10:00-20:00</p>")

      Poller.poll(robots_fetched(HoursTestSource, @now), @now)

      assert {:ok, @monday_hours, _read_at} = HoursOfOperation.latest("hours_test")
    end

    test "reads them again once they're a day old" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, DateTime.add(@now, -25, :hour))
      serve(page: "<p>pils</p><p>open 10:00-20:00</p>")

      Poller.poll(robots_fetched(HoursTestSource, @now), @now)

      assert {:ok, hours, _read_at} = HoursOfOperation.latest("hours_test")
      assert hours[1] == {~T[10:00:00], ~T[20:00:00]}
    end

    test "keeps the hours it knew, and says so, when the page lists none it can read" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, DateTime.add(@now, -25, :hour))
      serve(page: "<p>pils</p>")

      log = capture_log(fn -> Poller.poll(robots_fetched(HoursTestSource, @now), @now) end)

      assert log =~ "Can't read hours_test's hours"
      assert {:ok, @monday_hours, _read_at} = HoursOfOperation.latest("hours_test")
    end

    test "still archives the taps when the hours can't be stored" do
      Repo.query!("DROP TABLE hours_of_operation")
      serve(page: "<p>pils</p><p>open 12:00-22:00</p>")

      capture_log(fn -> Poller.poll(robots_fetched(HoursTestSource, @now), @now) end)

      assert %Check{result: :changed, source: "hours_test"} = last_check()
    end
  end

  describe "poll/2 logging" do
    # Tests log warnings and up; let the poller's info through, just here.
    setup do
      Logger.put_module_level(Poller, :info)
      on_exit(fn -> Logger.delete_module_level(Poller) end)
    end

    # Monday 30 November 2026, 3pm UTC; the test sources' venues keep UTC.
    @now ~U[2026-11-30 15:00:00Z]

    test "logs robots.txt's crawl delay and whether the tap list is allowed, on first fetching it" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: :forbidden)

      log = capture_log(fn -> Poller.poll(Poller.new(TestSource), @now) end)

      assert log =~
               "Fetched example.com/robots.txt: crawl delay 120s, tap list allowed; " <>
                 "next poll of test at 3:02pm (in 2m)"
    end

    test "logs robots.txt as unchanged when it is" do
      serve(page: "<p>pils</p>")

      log = capture_log(fn -> Poller.poll(stale_robots(TestSource), @now) end)

      assert log =~
               "Fetched example.com/robots.txt: unchanged; next poll of test at 3:01pm (in 1m)"
    end

    test "logs a changed crawl delay" do
      serve(page: "<p>pils</p>")
      state = stale_robots(TestSource)
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: :forbidden)

      log = capture_log(fn -> Poller.poll(state, @now) end)

      assert log =~ "Fetched example.com/robots.txt: crawl delay changed from 60s to 120s;"
    end

    test "logs the tap list becoming disallowed" do
      serve(page: "<p>pils</p>")
      state = stale_robots(TestSource)
      serve(robots: "User-agent: *\nDisallow: /taps\n", page: :forbidden)

      log = capture_log(fn -> Poller.poll(state, @now) end)

      assert log =~ "Fetched example.com/robots.txt: tap list now disallowed;"
    end

    test "logs why robots.txt couldn't be fetched" do
      serve(robots: {503, "300"}, page: :forbidden)

      log = capture_log(fn -> Poller.poll(Poller.new(TestSource), @now) end)

      assert log =~
               "Couldn't fetch example.com/robots.txt: status 503, Retry-After 300s; " <>
                 "next poll of test at 3:05pm (in 5m)"
    end

    test "logs whether the tap list changed" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)

      log = capture_log(fn -> Poller.poll(state, @now) end)
      assert log =~ "Fetched test's tap list: 1 change; next poll of test at 3:01pm (in 1m)"

      free_slot()
      log = capture_log(fn -> Poller.poll(state, @now) end)
      assert log =~ "Fetched test's tap list: unchanged; next poll of test at 3:01pm (in 1m)"
    end

    test "logs each tap that changed, after the poll" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      Poller.poll(state, @now)

      free_slot()
      serve(page: "<p>lager</p>")
      log = capture_log(fn -> Poller.poll(state, @now) end)

      assert log =~
               ~r/Fetched test's tap list: 1 change; next poll .*\n.*  Tap 1: now <p>lager<\/p>, 100% full; was <p>pils<\/p>/
    end

    test "logs only that the tap list changed, for a source that can't describe its taps" do
      serve(page: "<p>pils</p>")

      log = capture_log(fn -> Poller.poll(robots_fetched(SeparateHoursTestSource), @now) end)

      assert log =~ "Fetched separate_hours_test's tap list: changed; next poll"
    end

    test "logs a tap list with no taps" do
      serve(page: "")

      log = capture_log(fn -> Poller.poll(robots_fetched(TestSource), @now) end)

      assert log =~ "Fetched test's tap list: no taps found (page kept); next poll of test at"
    end

    test "logs a tap list that won't parse, and why" do
      serve(page: "<p>garbled</p>")

      log = capture_log(fn -> Poller.poll(robots_fetched(TestSource), @now) end)

      assert log =~ "Fetched test's tap list: couldn't parse (page kept): unexpected layout"
    end

    test "logs an error status, and the Retry-After it came with" do
      serve(page: {503, "300"})

      log = capture_log(fn -> Poller.poll(robots_fetched(TestSource), @now) end)

      assert log =~
               "Couldn't fetch test's tap list: status 503, Retry-After 300s; " <>
                 "next poll of test at 3:05pm (in 5m)"
    end

    test "logs a request that got no response" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      Req.Test.stub(HTTP, &Req.Test.transport_error(&1, :timeout))

      log = capture_log(fn -> Poller.poll(state, @now) end)

      assert log =~ "Couldn't fetch test's tap list: timeout; next poll of test at"
    end

    test "logs a tap list it skipped because robots.txt disallows it" do
      serve(robots: "User-agent: *\nDisallow: /taps\n", page: :forbidden)

      log = capture_log(fn -> Poller.poll(robots_fetched(TestSource), @now) end)

      assert log =~
               "Skipped test's tap list: disallowed by robots.txt; " <>
                 "next poll of test at 3:01pm (in 1m)"
    end

    test "logs the next poll on its mark, in a margin" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])
      serve(page: "<p>pils</p>")
      now = ~U[2026-11-30 11:01:00Z]

      log = capture_log(fn -> Poller.poll(robots_fetched(HoursTestSource, now), now) end)

      assert log =~
               "Fetched hours_test's tap list: changed; " <>
                 "next poll of hours_test at 11:10am (in 9m)"
    end

    test "logs the hours in full on first reading them" do
      serve(page: "<p>pils</p><p>open 10:00-20:00</p>")

      log = capture_log(fn -> Poller.poll(robots_fetched(HoursTestSource, @now), @now) end)

      assert log =~ "Read hours_test's hours: Mon–Sun 10:00am–8:00pm"
    end

    test "logs how the hours changed when they did" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-29 00:00:00Z])
      serve(page: "<p>pils</p><p>open 12:00-22:00</p>")

      log = capture_log(fn -> Poller.poll(robots_fetched(HoursTestSource, @now), @now) end)

      assert log =~
               "Read hours_test's hours: Tue 12:00pm–10:00pm, was closed; " <>
                 "Wed 12:00pm–10:00pm, was closed;"
    end

    test "logs nothing about the hours when they're unchanged" do
      all_week = Map.new(1..7, &{&1, {~T[12:00:00], ~T[22:00:00]}})
      :ok = HoursOfOperation.record("hours_test", all_week, ~U[2026-11-29 00:00:00Z])
      serve(page: "<p>pils</p><p>open 12:00-22:00</p>")

      log = capture_log(fn -> Poller.poll(robots_fetched(HoursTestSource, @now), @now) end)

      refute log =~ "Read hours_test's hours"
      assert {:ok, _hours, read_at} = HoursOfOperation.latest("hours_test")
      assert DateTime.compare(read_at, @now) == :eq
    end

    test "logs that the venue is closed when the next poll waits for the next margin" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])
      serve(page: :forbidden)

      log =
        capture_log(fn ->
          Poller.poll(Poller.new(HoursTestSource), ~U[2026-11-30 23:00:00Z])
        end)

      assert log =~
               "Fetched example.com/robots.txt: crawl delay 60s, tap list allowed; " <>
                 "closed until 12:00pm; next poll of hours_test at 11:00am (in 156h)"
    end

    test "logs that the venue is closed after the margin's last mark, and when it'll poll next" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])
      serve(page: "<p>pils</p>")
      now = ~U[2026-11-30 23:00:00Z]

      log = capture_log(fn -> Poller.poll(robots_fetched(HoursTestSource, now), now) end)

      assert log =~
               "Fetched hours_test's tap list: changed; closed until 12:00pm; " <>
                 "next poll of hours_test at 11:00am (in 156h)"
    end

    test "logs that the venue opens soon, and how often it polls until then" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])
      serve(page: :forbidden)

      log =
        capture_log(fn ->
          Poller.poll(Poller.new(HoursTestSource), ~U[2026-11-30 11:00:00Z])
        end)

      assert log =~ "hours_test opens at 12:00pm; polling every 10m until then"
    end

    test "logs that the venue is open, until when, and how often it polls" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: :forbidden)

      log = capture_log(fn -> Poller.poll(Poller.new(HoursTestSource), @now) end)

      assert log =~ "hours_test is open until 10:00pm; polling every 2m"
    end

    test "logs that the venue has closed, and until when it polls" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, ~U[2026-11-30 21:59:00Z])

      log = capture_log(fn -> Poller.poll(state, ~U[2026-11-30 22:00:00Z]) end)

      assert log =~ "hours_test closed at 10:00pm; polling every 10m until 11:00pm"
    end

    test "logs a period once, not with every poll" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, @now)

      log = capture_log(fn -> Poller.poll(state, @now) end)

      refute log =~ "is open until"
    end

    test "doesn't log the period until robots.txt says how often it may poll" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])
      serve(robots: {503, nil}, page: :forbidden)

      log = capture_log(fn -> Poller.poll(Poller.new(HoursTestSource), @now) end)

      refute log =~ "is open until"
    end

    test "logs that the venue is closed, until when, and when it'll poll next" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])

      log =
        capture_log(fn ->
          Poller.poll(Poller.new(HoursTestSource), ~U[2026-11-30 03:00:00Z])
        end)

      assert log =~ "Not polling hours_test: closed until 12:00pm; next poll at 11:00am (in 8h)"
    end

    test "gives hours and minutes both when the wait has both" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])

      log =
        capture_log(fn ->
          Poller.poll(Poller.new(HoursTestSource), ~U[2026-11-30 09:32:00Z])
        end)

      assert log =~ "next poll at 11:00am (in 1h 28m)"
    end

    test "gives the next poll's time to the minute, however far into a second it is" do
      :ok = HoursOfOperation.record("hours_test", @monday_hours, ~U[2026-11-30 00:00:00Z])

      log =
        capture_log(fn ->
          Poller.poll(Poller.new(HoursTestSource), ~U[2026-11-30 03:00:00.654321Z])
        end)

      assert log =~ "next poll at 11:00am"
    end

    test "logs that the site's request slot is held, and when it'll poll next" do
      :ok = RateLimit.claim("example.com", 42_000)
      serve(robots: :forbidden, page: :forbidden)

      log = capture_log(fn -> Poller.poll(Poller.new(TestSource), @now) end)

      assert log =~
               "Not polling test: example.com's request slot is held; " <>
                 "next poll at 3:01pm (in 42s)"
    end

    test "logs why the site's request slot couldn't be claimed" do
      Repo.query!("DROP TABLE request_slots")
      serve(robots: :forbidden, page: :forbidden)

      log = capture_log(fn -> Poller.poll(Poller.new(TestSource), @now) end)

      assert log =~ "Not polling test: can't claim example.com's request slot: "
      assert log =~ "next poll at 3:01pm (in 1m)"
    end
  end

  describe "start_link/1" do
    setup {Req.Test, :set_req_test_from_context}

    test "polls as soon as it starts" do
      serve(page: :forbidden)

      pid = start_supervised!({Poller, TestSource})
      %{poller: poller} = :sys.get_state(pid)

      assert poller.robots
    end

    test "schedules the next poll after the delay" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")

      pid = start_supervised!({Poller, TestSource})
      %{timer: timer} = :sys.get_state(pid)

      assert Process.read_timer(timer) in 119_000..120_000
    end

    test "polls again when the delay is up" do
      serve(page: "<p>pils</p>")
      pid = start_supervised!({Poller, TestSource})
      _ = :sys.get_state(pid)

      free_slot()
      send(pid, :poll)
      _ = :sys.get_state(pid)

      assert %Check{result: :changed, source: "test"} = last_check()
    end

    test "refuses a source whose hours are on a page other than its tap list" do
      assert Poller.start_link(SeparateHoursTestSource) ==
               {:error, {:hours_page_unsupported, SeparateHoursTestSource}}
    end

    test "can run one poller per source under the same supervisor" do
      assert Poller.child_spec(TestSource).id != Poller.child_spec(OtherSource).id
    end
  end

  defp free_slot, do: Repo.delete_all(Slot)

  # A poller whose robots.txt (from the stub served) is a day old, with the
  # site's slot free, so its next poll fetches robots.txt again.
  defp stale_robots(source) do
    state = robots_fetched(source)
    %{state | robots_fetched_at: state.robots_fetched_at - @day_ms}
  end

  # A poller that has fetched robots.txt (from the stub served), with the
  # site's slot free again, so its next poll fetches the page.
  defp robots_fetched(source, now \\ DateTime.utc_now()) do
    {_delay, state} = Poller.poll(Poller.new(source), now)
    assert state.robots
    free_slot()
    state
  end

  defp last_check, do: Check |> last(:id) |> Repo.one()

  # Answers robots.txt (empty by default) and the tap page. Each is a body,
  # a {status, retry_after} error, or :forbidden to fail the test if requested.
  defp serve(responses) do
    robots = Keyword.get(responses, :robots, "")
    page = Keyword.fetch!(responses, :page)

    Req.Test.stub(HTTP, fn conn ->
      case conn.request_path do
        "/robots.txt" -> respond(conn, robots, "robots.txt")
        "/taps" -> respond(conn, page, "the tap page")
      end
    end)
  end

  defp respond(_conn, :forbidden, what), do: flunk("requested #{what}")

  defp respond(conn, {status, nil}, _what), do: Plug.Conn.send_resp(conn, status, "")

  defp respond(conn, {status, retry_after}, _what) do
    conn
    |> Plug.Conn.put_resp_header("retry-after", retry_after)
    |> Plug.Conn.send_resp(status, "")
  end

  defp respond(conn, body, _what), do: Plug.Conn.send_resp(conn, 200, body)
end
