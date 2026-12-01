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

  import ExUnit.CaptureLog

  # Monday 30 November 2026. The test sources' venues keep UTC; HoursTestSource
  # is open on Mondays only, 12:00 to 22:00, when its hours are recorded.
  @monday_hours %{1 => {~T[12:00:00], ~T[22:00:00]}}
  @t ~U[2026-11-30 15:00:00Z]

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
      robots = RobotsTxt.parse("User-agent: *\nCrawl-delay: soon\n")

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

  describe "first_check/2" do
    test "is the first scheduled check after now, and sends nothing" do
      serve(robots: :forbidden, page: :forbidden)

      assert {at, state} = Poller.first_check(Poller.new(TestSource), ~U[2026-11-30 15:00:30Z])
      assert at == ~U[2026-11-30 15:01:00Z]
      assert same_time?(state.due, at)
    end

    test "waits for the next scheduled check while the venue is closed" do
      record_hours()
      serve(robots: :forbidden, page: :forbidden)

      assert {~U[2026-11-30 11:00:00Z], _state} =
               Poller.first_check(Poller.new(HoursTestSource), ~U[2026-11-30 03:00:00Z])
    end
  end

  describe "check/2" do
    test "fetches robots.txt alone first, and comes back for the page after the crawl delay" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: :forbidden)

      assert {next, state} = Poller.check(due(TestSource, @t), @t)
      assert same_time?(next, later(120))
      assert state.robots
      assert same_time?(state.due, @t)
      assert Repo.aggregate(Check, :count) == 0
    end

    test "then fetches the page and archives the taps, and checks again at the next scheduled time" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)

      assert {next, state} = Poller.check(state, later(60))
      assert same_time?(next, later(120))
      assert same_time?(state.due, later(120))
      assert %Check{result: :changed, source: "test"} = last_check()
    end

    test "records a page with no taps as a failure, keeping the page" do
      serve(page: "")

      Poller.check(robots_fetched(TestSource), later(60))

      assert %Check{result: :error, error: ":no_taps", html_gz: html_gz} = last_check()
      assert :zlib.gunzip(html_gz) == ""
    end

    test "records a page that won't parse as a failure, keeping the page" do
      serve(page: "<p>garbled</p>")

      Poller.check(robots_fetched(TestSource), later(60))

      assert %Check{result: :error, error: error, html_gz: html_gz} = last_check()
      assert error =~ "unexpected layout"
      assert :zlib.gunzip(html_gz) == "<p>garbled</p>"
    end

    test "records an error status, and checks next no sooner than the server asks" do
      serve(page: {503, "300"})

      assert {next, _state} = Poller.check(robots_fetched(TestSource), later(60))
      assert same_time?(next, later(360))
      assert %Check{result: :error, error: "{:status, 503, 300}"} = last_check()
    end

    test "never checks sooner than the crawl delay, whatever the server asks" do
      serve(page: {503, "5"})

      assert {next, _state} = Poller.check(robots_fetched(TestSource), later(60))
      assert same_time?(next, later(120))
    end

    test "records a disallowed page without fetching it, and checks at the next scheduled time" do
      serve(robots: "User-agent: *\nDisallow: /taps\n", page: :forbidden)

      assert {next, _state} = Poller.check(robots_fetched(TestSource), later(60))
      assert same_time?(next, later(120))
      assert %Check{result: :error, error: ":disallowed"} = last_check()
    end

    test "fetches nothing else, and keeps no robots.txt, when robots.txt can't be reached" do
      serve(robots: {503, nil}, page: :forbidden)

      assert {next, state} = Poller.check(due(TestSource, @t), @t)
      assert same_time?(next, later(60))
      assert %Check{result: :error, error: "{:robots_txt, {:status, 503, nil}}"} = last_check()
      assert state.robots == nil
    end

    test "fetches nothing else, and waits as long as asked, when robots.txt answers 429" do
      serve(robots: {429, "600"}, page: :forbidden)

      assert {next, state} = Poller.check(due(TestSource, @t), @t)
      assert same_time?(next, later(600))
      assert state.robots == nil
      assert RateLimit.claim("example.com", 0, later(599)) == {:wait, 1000}
    end

    test "reuses robots.txt for a day" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")
      state = robots_fetched(TestSource)

      serve(robots: :forbidden, page: "<p>pils</p>")

      assert {_next, _state} = Poller.check(state, later(120))
      assert %Check{result: :changed} = last_check()
    end

    test "fetches robots.txt again, and only that, once it's a day old" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      day_later = DateTime.add(@t, 1, :day)

      serve(robots: "User-agent: *\nCrawl-delay: 300\n", page: :forbidden)

      assert {next, _state} = Poller.check(%{state | due: day_later}, day_later)
      assert same_time?(next, DateTime.add(day_later, 300))
    end
  end

  describe "check/2 and the site's request slot" do
    test "sends nothing while the slot is held, and comes back for the same check when it's free" do
      :ok = RateLimit.claim("example.com", 300_000, @t)
      serve(robots: :forbidden, page: :forbidden)

      assert {next, state} = Poller.check(due(TestSource, later(10)), later(10))
      assert same_time?(next, later(300))
      assert same_time?(state.due, later(10))
      assert Repo.aggregate(Check, :count) == 0
    end

    test "holds the slot for the crawl delay from the request's start" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")

      Poller.check(robots_fetched(TestSource), later(120))

      assert RateLimit.claim("example.com", 0, later(239)) == {:wait, 1000}
      assert RateLimit.claim("example.com", 0, later(240)) == :ok
    end

    test "holds the slot for as long as the server asks, from the request's start" do
      serve(page: {503, "300"})

      Poller.check(robots_fetched(TestSource), later(60))

      assert RateLimit.claim("example.com", 0, later(359)) == {:wait, 1000}
    end

    test "holds the slot for the crawl delay even if the check then crashes" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      Req.Test.stub(HTTP, fn _conn -> raise "crashed while fetching the tap page" end)

      assert_raise RuntimeError, fn -> Poller.check(state, later(120)) end

      assert RateLimit.claim("example.com", 0, later(239)) == {:wait, 1000}
    end

    test "holds the slot for as long as the server asks even if archiving the failure crashes" do
      serve(page: {503, "300"})
      state = robots_fetched(TestSource)
      Repo.query!("DROP TABLE checks")

      assert_raise Exqlite.Error, fn -> Poller.check(state, later(60)) end

      assert RateLimit.claim("example.com", 0, later(359)) == {:wait, 1000}
    end

    test "sends nothing, and comes back for the same check a minute later, when the slot can't be claimed" do
      Repo.query!("DROP TABLE request_slots")
      serve(robots: :forbidden, page: :forbidden)

      assert {next, state} = Poller.check(due(TestSource, @t), @t)
      assert same_time?(next, later(60))
      assert same_time?(state.due, @t)
      assert Repo.aggregate(Check, :count) == 0
    end
  end

  describe "check/2 and the tap list's redirects" do
    setup do
      serve(page: "<p>pils</p>")
      %{state: robots_fetched(TestSource)}
    end

    test "follows a redirect within the site at once, and archives the page it lands on", %{
      state: state
    } do
      serve_urls(%{
        "https://example.com/taps" => {:redirect, 301, "/draft"},
        "https://example.com/draft" => "<p>pils</p>"
      })

      assert {next, _state} = Poller.check(state, later(60))
      assert same_time?(next, later(120))
      assert %Check{result: :changed, source: "test"} = last_check()
    end

    test "after a permanent redirect, asks the new address from then on", %{state: state} do
      serve_urls(%{
        "https://example.com/taps" => {:redirect, 308, "/draft"},
        "https://example.com/draft" => "<p>pils</p>"
      })

      {next, state} = Poller.check(state, later(60))
      serve_urls(%{"https://example.com/draft" => "<p>lager</p>"})

      assert {_next, _state} = Poller.check(state, next)
      assert %Check{result: :changed} = last_check()
    end

    test "after a temporary redirect, keeps asking the original address", %{state: state} do
      serve_urls(%{
        "https://example.com/taps" => {:redirect, 302, "/draft"},
        "https://example.com/draft" => "<p>pils</p>"
      })

      {next, state} = Poller.check(state, later(60))
      serve_urls(%{"https://example.com/taps" => "<p>lager</p>"})

      assert {_next, _state} = Poller.check(state, next)
      assert %Check{result: :changed} = last_check()
    end

    test "skips a page a redirect points to that robots.txt disallows, without fetching it" do
      # A robots.txt of its own, after the one the setup fetched at 3:00pm
      serve(robots: "User-agent: *\nDisallow: /private\n", page: "<p>pils</p>")
      state = robots_fetched(TestSource, later(60))
      serve_urls(%{"https://example.com/taps" => {:redirect, 301, "/private/taps"}})

      assert {next, _state} = Poller.check(state, later(120))
      assert same_time?(next, later(180))
      assert %Check{result: :error, error: ":disallowed"} = last_check()
    end

    test "on a redirect to another site, fetches that site's robots.txt at once, then the page",
         %{
           state: state
         } do
      serve_urls(%{"https://example.com/taps" => {:redirect, 301, "https://example.org/taps"}})

      assert {next, state} = Poller.check(state, later(60))
      assert same_time?(next, later(60))
      assert state.robots == nil
      assert Repo.aggregate(Check, :count) == 0

      serve_urls(%{
        "https://example.org/robots.txt" => "User-agent: *\nCrawl-delay: 120\n",
        "https://example.org/taps" => "<p>pils</p>"
      })

      assert {next, state} = Poller.check(state, next)
      assert same_time?(next, later(180))
      assert {_next, _state} = Poller.check(state, next)
      assert %Check{result: :changed, source: "test"} = last_check()
    end

    test "holds the first site's slot for its crawl delay after a redirect to another site", %{
      state: state
    } do
      serve_urls(%{"https://example.com/taps" => {:redirect, 301, "https://example.org/taps"}})

      Poller.check(state, later(60))

      assert RateLimit.claim("example.com", 0, later(119)) == {:wait, 1000}
      assert RateLimit.claim("example.org", 0, later(60)) == :ok
    end

    test "fails after more than five redirects in a row, and starts from the original address again",
         %{state: state} do
      serve_urls(%{"https://example.com/taps" => {:redirect, 301, "/taps"}})

      assert {next, state} = Poller.check(state, later(60))
      assert same_time?(next, later(120))
      assert %Check{result: :error, error: ":too_many_redirects"} = last_check()

      serve_urls(%{"https://example.com/taps" => "<p>pils</p>"})
      assert {_next, _state} = Poller.check(state, next)
      assert %Check{result: :changed} = last_check()
    end

    test "counts redirects to other sites toward the five", %{state: state} do
      serve_urls(%{"https://example.com/taps" => {:redirect, 301, "https://example.org/taps"}})

      assert {_next, _state} = Poller.check(%{state | hops: 5}, later(60))
      assert %Check{result: :error, error: ":too_many_redirects"} = last_check()
    end
  end

  describe "check/2 and hours of operation" do
    setup do
      record_hours()
    end

    test "checks every minute while the venue is open" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, ~U[2026-11-30 14:59:00Z])

      assert {next, _state} = Poller.check(%{state | due: @t}, @t)
      assert same_time?(next, ~U[2026-11-30 15:01:00Z])
    end

    test "checks every 10 minutes in the hour before opening, from an hour before" do
      serve(page: "<p>pils</p>")

      # robots.txt at 11:00, the page a minute later, then the next mark
      {next, state} = Poller.check(due(HoursTestSource, at("11:00")), at("11:00"))
      assert same_time?(next, at("11:01"))
      assert {next, state} = Poller.check(state, next)
      assert same_time?(next, at("11:10"))
      assert {next, _state} = Poller.check(state, next)
      assert same_time?(next, at("11:20"))
    end

    test "checks at opening time, then every minute" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, at("11:49"))

      assert {next, state} = Poller.check(%{state | due: at("11:50")}, at("11:50"))
      assert same_time?(next, at("12:00"))
      assert {next, _state} = Poller.check(state, next)
      assert same_time?(next, at("12:01"))
    end

    test "checks every 10 minutes from closing time until an hour after, then not until the next margin" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, at("21:59"))

      assert {next, state} = Poller.check(%{state | due: at("22:00")}, at("22:00"))
      assert same_time?(next, at("22:10"))
      assert {next, _state} = Poller.check(%{state | due: at("23:00")}, at("23:00"))
      assert same_time?(next, ~U[2026-12-07 11:00:00Z])
    end

    test "starts a check the server held back as soon as allowed, then resumes the schedule" do
      serve(page: {503, "900"})
      state = robots_fetched(HoursTestSource, at("11:09"))

      assert {next, state} = Poller.check(%{state | due: at("11:10")}, at("11:10"))
      assert same_time?(next, at("11:25"))

      serve(page: "<p>pils</p>")
      assert {next, _state} = Poller.check(state, next)
      assert same_time?(next, at("11:30"))
    end

    test "starts a check the crawl delay held back as soon as allowed, then resumes the schedule" do
      serve(robots: "User-agent: *\nCrawl-delay: 900\n", page: "<p>pils</p>")

      # robots.txt at 11:00 asks for 15 minutes: the page at 11:15
      {next, state} = Poller.check(due(HoursTestSource, at("11:00")), at("11:00"))
      assert same_time?(next, at("11:15"))
      assert {next, _state} = Poller.check(state, next)
      assert same_time?(next, at("11:30"))
    end

    test "counts from the check's scheduled time when it runs a little early" do
      serve(page: "<p>pils</p>")
      {next, state} = Poller.check(due(HoursTestSource, at("11:00")), at("11:00"))
      {_next, state} = Poller.check(state, next)

      # The check due at 11:10 runs 0.3ms early: the next is still 11:20
      early = DateTime.add(at("11:10"), -300, :microsecond)
      assert {next, _state} = Poller.check(state, early)
      assert same_time?(next, at("11:20"))
    end

    test "fetches the page after robots.txt even if the venue has closed by then" do
      serve(page: "<p>pils</p>")

      {next, state} = Poller.check(due(HoursTestSource, at("23:00")), at("23:00"))
      assert same_time?(next, at("23:01"))
      assert {next, _state} = Poller.check(state, next)
      assert same_time?(next, ~U[2026-12-07 11:00:00Z])
      assert %Check{result: :changed} = last_check()
    end

    test "checks every minute, at any hour, until the venue's hours are known" do
      Repo.delete_all(HoursOfOperation.Listing)
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, at("03:00"))

      assert {next, _state} = Poller.check(state, at("03:01"))
      assert same_time?(next, at("03:02"))
    end
  end

  describe "check/2 reading hours of operation" do
    test "reads the hours from the tap list page when none are known" do
      serve(page: "<p>pils</p><p>open 10:00-20:00</p>")

      Poller.check(robots_fetched(HoursTestSource), later(60))

      assert {:ok, hours, read_at} = HoursOfOperation.latest("hours_test")
      assert hours[1] == {~T[10:00:00], ~T[20:00:00]}
      assert DateTime.compare(read_at, later(60)) == :eq
    end

    test "doesn't read them again within a day, however often it checks" do
      record_hours(DateTime.add(@t, -23, :hour))
      serve(page: "<p>pils</p><p>open 10:00-20:00</p>")

      Poller.check(robots_fetched(HoursTestSource), later(60))

      assert {:ok, @monday_hours, _read_at} = HoursOfOperation.latest("hours_test")
    end

    test "reads them again once they're a day old" do
      record_hours(DateTime.add(@t, -25, :hour))
      serve(page: "<p>pils</p><p>open 10:00-20:00</p>")

      Poller.check(robots_fetched(HoursTestSource), later(60))

      assert {:ok, hours, _read_at} = HoursOfOperation.latest("hours_test")
      assert hours[1] == {~T[10:00:00], ~T[20:00:00]}
    end

    test "schedules the next check by the hours it has just read" do
      record_hours(DateTime.add(at("11:01"), -25, :hour))
      serve(page: "<p>pils</p><p>open 14:00-22:00</p>")
      state = robots_fetched(HoursTestSource, at("11:00"))

      # By the hours read at 11:01, the margin before opening begins at 13:00
      assert {next, _state} = Poller.check(state, at("11:01"))
      assert same_time?(next, at("13:00"))
    end

    test "keeps the hours it knew, and says so, when the page lists none it can read" do
      record_hours(DateTime.add(@t, -25, :hour))
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource)

      log = capture_log(fn -> Poller.check(state, later(60)) end)

      assert log =~ "Can't read hours_test's hours"
      assert {:ok, @monday_hours, _read_at} = HoursOfOperation.latest("hours_test")
    end

    test "still archives the taps when the hours can't be stored" do
      Repo.query!("DROP TABLE hours_of_operation")
      serve(page: "<p>pils</p><p>open 12:00-22:00</p>")
      state = robots_fetched(HoursTestSource)

      capture_log(fn -> Poller.check(state, later(60)) end)

      assert %Check{result: :changed, source: "hours_test"} = last_check()
    end
  end

  describe "logging" do
    # Tests log warnings and up; let the poller's info through, just here.
    setup do
      Logger.put_module_level(Poller, :info)
      on_exit(fn -> Logger.delete_module_level(Poller) end)
    end

    test "logs robots.txt's crawl delay and whether the tap list is allowed, on first fetching it" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: :forbidden)

      log = capture_log(fn -> Poller.check(due(TestSource, @t), @t) end)

      assert log =~
               "Fetched example.com/robots.txt: crawl delay 120s, tap list allowed; " <>
                 "next poll of test at 3:02pm (in 2m)"
    end

    test "logs robots.txt as unchanged when it is" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)

      log = capture_log(fn -> Poller.check(stale(state), day_later()) end)

      assert log =~
               "Fetched example.com/robots.txt: unchanged; next poll of test at 3:01pm (in 1m)"
    end

    test "logs a changed crawl delay" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: :forbidden)

      log = capture_log(fn -> Poller.check(stale(state), day_later()) end)

      assert log =~ "Fetched example.com/robots.txt: crawl delay 60s → 120s; next poll"
    end

    test "logs both a changed crawl delay and the tap list becoming disallowed" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      serve(robots: "User-agent: *\nCrawl-delay: 120\nDisallow: /taps\n", page: :forbidden)

      log = capture_log(fn -> Poller.check(stale(state), day_later()) end)

      assert log =~
               "Fetched example.com/robots.txt: crawl delay 60s → 120s; " <>
                 "tap list allowed → disallowed; next poll"
    end

    test "logs the tap list becoming disallowed" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      serve(robots: "User-agent: *\nDisallow: /taps\n", page: :forbidden)

      log = capture_log(fn -> Poller.check(stale(state), day_later()) end)

      assert log =~ "Fetched example.com/robots.txt: tap list allowed → disallowed; next poll"
    end

    test "logs why robots.txt couldn't be fetched" do
      serve(robots: {503, "300"}, page: :forbidden)

      log = capture_log(fn -> Poller.check(due(TestSource, @t), @t) end)

      assert log =~
               "Couldn't fetch example.com/robots.txt: status 503, Retry-After 300s; " <>
                 "next poll of test at 3:05pm (in 5m)"
    end

    test "logs whether the tap list changed" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)

      {log, {next, state}} = with_log(fn -> Poller.check(state, later(60)) end) |> swap()
      assert log =~ "Fetched test's tap list: 1 change; next poll of test at 3:02pm (in 1m)"

      log = capture_log(fn -> Poller.check(state, next) end)
      assert log =~ "Fetched test's tap list: unchanged; next poll of test at 3:03pm (in 1m)"
    end

    test "logs each tap that changed, after the check's line" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      {next, state} = Poller.check(state, later(60))

      serve(page: "<p>lager</p>")
      log = capture_log(fn -> Poller.check(state, next) end)

      assert log =~
               ~r/Fetched test's tap list: 1 change; next poll .*\n.*  Tap 1: <p>pils<\/p> → <p>lager<\/p>, 100% full/
    end

    test "logs only that the tap list changed, for a source that can't describe its taps" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(SeparateHoursTestSource)

      log = capture_log(fn -> Poller.check(state, later(60)) end)

      assert log =~ "Fetched separate_hours_test's tap list: changed; next poll"
    end

    test "logs a tap list with no taps" do
      serve(page: "")

      log = capture_log(fn -> Poller.check(robots_fetched(TestSource), later(60)) end)

      assert log =~ "Fetched test's tap list: no taps found (page kept); next poll of test at"
    end

    test "logs a tap list that won't parse, and why" do
      serve(page: "<p>garbled</p>")

      log = capture_log(fn -> Poller.check(robots_fetched(TestSource), later(60)) end)

      assert log =~ "Fetched test's tap list: couldn't parse (page kept): unexpected layout"
    end

    test "logs an error status, and the Retry-After it came with" do
      serve(page: {503, "300"})

      log = capture_log(fn -> Poller.check(robots_fetched(TestSource), later(60)) end)

      assert log =~
               "Couldn't fetch test's tap list: status 503, Retry-After 300s; " <>
                 "next poll of test at 3:06pm (in 5m)"
    end

    test "logs a request that got no response" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      Req.Test.stub(HTTP, &Req.Test.transport_error(&1, :timeout))

      log = capture_log(fn -> Poller.check(state, later(60)) end)

      assert log =~ "Couldn't fetch test's tap list: timeout; next poll of test at"
    end

    test "logs a tap list it skipped because robots.txt disallows it" do
      serve(robots: "User-agent: *\nDisallow: /taps\n", page: :forbidden)

      log = capture_log(fn -> Poller.check(robots_fetched(TestSource), later(60)) end)

      assert log =~
               "Skipped test's tap list: disallowed by robots.txt; " <>
                 "next poll of test at 3:02pm (in 1m)"
    end

    test "logs each redirect it follows" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)

      serve_urls(%{
        "https://example.com/taps" => {:redirect, 301, "/draft"},
        "https://example.com/draft" => "<p>pils</p>"
      })

      log = capture_log(fn -> Poller.check(state, later(60)) end)

      moved =
        line_index(
          log,
          "test's tap list moved: https://example.com/taps → https://example.com/draft"
        )

      fetched = line_index(log, "Fetched test's tap list: 1 change;")
      assert moved < fetched
    end

    test "logs a move to another site, and that it polls there at once" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      serve_urls(%{"https://example.com/taps" => {:redirect, 301, "https://example.org/taps"}})

      log = capture_log(fn -> Poller.check(state, later(60)) end)

      assert log =~ "test's tap list moved: https://example.com/taps → https://example.org/taps"

      line =
        log |> String.split("\n") |> Enum.find(&(&1 =~ "Not polling test: moved to example.org"))

      assert line =~ "Not polling test: moved to example.org; polling new location now"
      refute line =~ "next poll"
    end

    test "logs too many redirects" do
      serve(page: "<p>pils</p>")
      state = robots_fetched(TestSource)
      serve_urls(%{"https://example.com/taps" => {:redirect, 302, "/taps"}})

      log = capture_log(fn -> Poller.check(state, later(60)) end)

      assert log =~
               "Couldn't fetch test's tap list: more than 5 redirects; " <>
                 "next poll of test at 3:02pm (in 1m)"
    end

    test "logs the next check on its mark, in a margin" do
      record_hours()
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, at("11:00"))

      log = capture_log(fn -> Poller.check(state, at("11:01")) end)

      assert log =~
               "Fetched hours_test's tap list: changed; " <>
                 "next poll of hours_test at 11:10am (in 9m)"
    end

    test "logs the hours in full on first reading them" do
      serve(page: "<p>pils</p><p>open 10:00-20:00</p>")

      log = capture_log(fn -> Poller.check(robots_fetched(HoursTestSource), later(60)) end)

      assert log =~ "Read hours_test's hours: Mon–Sun 10:00am–8:00pm"
    end

    test "logs how the hours changed when they did" do
      record_hours(DateTime.add(@t, -2, :day))
      serve(page: "<p>pils</p><p>open 12:00-22:00</p>")

      log = capture_log(fn -> Poller.check(robots_fetched(HoursTestSource), later(60)) end)

      assert log =~
               "Read hours_test's hours: Tue closed → 12:00pm–10:00pm; " <>
                 "Wed closed → 12:00pm–10:00pm;"
    end

    test "logs nothing about the hours when they're unchanged" do
      all_week = Map.new(1..7, &{&1, {~T[12:00:00], ~T[22:00:00]}})
      :ok = HoursOfOperation.record("hours_test", all_week, DateTime.add(@t, -2, :day))
      serve(page: "<p>pils</p><p>open 12:00-22:00</p>")

      log = capture_log(fn -> Poller.check(robots_fetched(HoursTestSource), later(60)) end)

      refute log =~ "Read hours_test's hours"
      assert {:ok, _hours, read_at} = HoursOfOperation.latest("hours_test")
      assert DateTime.compare(read_at, later(60)) == :eq
    end

    test "logs that the venue is closed when the next check waits for the next margin" do
      record_hours()
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, at("22:59"))

      log = capture_log(fn -> Poller.check(%{state | due: at("23:00")}, at("23:00")) end)

      assert log =~
               "Fetched hours_test's tap list: changed; closed until 12:00pm; " <>
                 "next poll of hours_test at 11:00am (in 6d 12h)"
    end

    test "logs that the venue is closed, until when, and when it'll check next, on starting while closed" do
      record_hours()

      log =
        capture_log(fn ->
          Poller.first_check(Poller.new(HoursTestSource), ~U[2026-11-30 03:00:00Z])
        end)

      assert log =~ "Not polling hours_test: closed until 12:00pm; next poll at 11:00am (in 8h)"
    end

    test "gives hours and minutes both when the wait has both" do
      record_hours()

      log =
        capture_log(fn ->
          Poller.first_check(Poller.new(HoursTestSource), ~U[2026-11-30 09:32:00Z])
        end)

      assert log =~ "next poll at 11:00am (in 1h 28m)"
    end

    test "logs that the venue opens soon, and how often it checks until then" do
      record_hours()
      serve(page: :forbidden)

      log = capture_log(fn -> Poller.check(due(HoursTestSource, at("11:00")), at("11:00")) end)

      assert log =~ "hours_test opens at 12:00pm; polling every 10m until then"
    end

    test "logs that the venue is open, until when, and how often it checks" do
      record_hours()
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, at("14:58"))

      log = capture_log(fn -> Poller.check(%{state | due: @t}, @t) end)

      assert log =~ "hours_test is open until 10:00pm; polling every 2m"
    end

    test "logs that the venue has closed, and until when it checks" do
      record_hours()
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, at("21:59"))

      log = capture_log(fn -> Poller.check(%{state | due: at("22:00")}, at("22:00")) end)

      assert log =~ "hours_test closed at 10:00pm; polling every 10m until 11:00pm"
    end

    test "logs a period once, not with every check" do
      record_hours()
      serve(page: "<p>pils</p>")
      state = robots_fetched(HoursTestSource, at("14:59"))
      {next, state} = Poller.check(%{state | due: @t}, @t)

      log = capture_log(fn -> Poller.check(state, next) end)

      refute log =~ "is open until"
    end

    test "logs that the site's request slot is held, and when it'll check next" do
      :ok = RateLimit.claim("example.com", 42_000, @t)
      serve(robots: :forbidden, page: :forbidden)

      log = capture_log(fn -> Poller.check(due(TestSource, @t), @t) end)

      assert log =~
               "Not polling test: example.com's request slot is held; " <>
                 "next poll at 3:00pm (in 42s)"
    end

    test "logs why the site's request slot couldn't be claimed" do
      Repo.query!("DROP TABLE request_slots")
      serve(robots: :forbidden, page: :forbidden)

      log = capture_log(fn -> Poller.check(due(TestSource, @t), @t) end)

      assert log =~ "Not polling test: can't claim example.com's request slot: "
      assert log =~ "next poll at 3:01pm (in 1m)"
    end
  end

  describe "start_link/1" do
    setup {Req.Test, :set_req_test_from_context}

    test "schedules its first check, and sends nothing until then" do
      serve(robots: :forbidden, page: :forbidden)

      pid = start_supervised!({Poller, TestSource})
      %{timer: timer} = :sys.get_state(pid)

      assert Process.read_timer(timer) in 0..60_000
    end

    test "checks when its timer fires" do
      serve(page: :forbidden)
      pid = start_supervised!({Poller, TestSource})

      send(pid, :check)
      %{poller: poller} = :sys.get_state(pid)

      assert poller.robots
    end

    test "refuses a source whose hours are on a page other than its tap list" do
      assert Poller.start_link(SeparateHoursTestSource) ==
               {:error, {:hours_page_unsupported, SeparateHoursTestSource}}
    end

    test "can run one poller per source under the same supervisor" do
      assert Poller.child_spec(TestSource).id != Poller.child_spec(OtherSource).id
    end
  end

  defp same_time?(a, b), do: DateTime.compare(a, b) == :eq

  # Which line of `log` holds `text`. A line is matched on its own, whatever
  # colors a terminal adds around it.
  defp line_index(log, text) do
    index = log |> String.split("\n") |> Enum.find_index(&(&1 =~ text))
    assert index, "no line holds #{inspect(text)}"
    index
  end

  # A poller whose check is due at `due`.
  defp due(source, due), do: %{Poller.new(source) | due: due}

  # A poller that has fetched robots.txt (from the stub served) on a check due
  # at `now`, so its next check, a minute later, fetches the page.
  defp robots_fetched(source, now \\ @t) do
    {next, state} = Poller.check(due(source, now), now)
    assert state.robots
    assert same_time?(next, DateTime.add(now, Poller.delay(state.robots), :millisecond))
    state
  end

  # The same poller a day on, when its robots.txt is due again.
  defp stale(state), do: %{state | due: day_later()}
  defp day_later, do: DateTime.add(@t, 1, :day)

  defp record_hours(read_at \\ ~U[2026-11-30 00:00:00Z]),
    do: :ok = HoursOfOperation.record("hours_test", @monday_hours, read_at)

  defp at(time), do: DateTime.new!(~D[2026-11-30], Time.from_iso8601!(time <> ":00"))

  defp later(seconds), do: DateTime.add(@t, seconds, :second)

  defp swap({result, log}), do: {log, result}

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

  # Answers each address in `responses`, and fails the test if any other is
  # requested.
  defp serve_urls(responses) do
    Req.Test.stub(HTTP, fn conn ->
      url = "#{conn.scheme}://#{conn.host}#{conn.request_path}"
      respond(conn, Map.get(responses, url, :forbidden), url)
    end)
  end

  defp respond(_conn, :forbidden, what), do: flunk("requested #{what}")

  defp respond(conn, {:redirect, status, location}, _what) do
    conn
    |> Plug.Conn.put_resp_header("location", location)
    |> Plug.Conn.send_resp(status, "")
  end

  defp respond(conn, {status, nil}, _what), do: Plug.Conn.send_resp(conn, status, "")

  defp respond(conn, {status, retry_after}, _what) do
    conn
    |> Plug.Conn.put_resp_header("retry-after", retry_after)
    |> Plug.Conn.send_resp(status, "")
  end

  defp respond(conn, body, _what), do: Plug.Conn.send_resp(conn, 200, body)
end
