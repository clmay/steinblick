defmodule Steinblick.PollerTest do
  use Steinblick.DataCase

  alias Steinblick.Archive.Check
  alias Steinblick.{HTTP, Poller, TestSource}

  @day_ms 24 * 60 * 60 * 1000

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

      assert {120_000, _state} = Poller.poll(Poller.new(TestSource))
      assert %Check{result: :changed, source: "test"} = last_check()
    end

    test "records a page with no taps as a failure, keeping the page" do
      serve(page: "")

      Poller.poll(Poller.new(TestSource))

      assert %Check{result: :error, error: ":no_taps", html_gz: html_gz} = last_check()
      assert :zlib.gunzip(html_gz) == ""
    end

    test "records a page that won't parse as a failure, keeping the page" do
      serve(page: "<p>garbled</p>")

      Poller.poll(Poller.new(TestSource))

      assert %Check{result: :error, error: error, html_gz: html_gz} = last_check()
      assert error =~ "unexpected layout"
      assert :zlib.gunzip(html_gz) == "<p>garbled</p>"
    end

    test "records an error status and waits as long as the server asks" do
      serve(page: {503, "300"})

      assert {300_000, _state} = Poller.poll(Poller.new(TestSource))
      assert %Check{result: :error, error: "{:status, 503, 300}"} = last_check()
    end

    test "never waits less than the crawl delay, whatever the server asks" do
      serve(page: {503, "5"})

      assert {60_000, _state} = Poller.poll(Poller.new(TestSource))
    end

    test "records a disallowed page without fetching it" do
      serve(robots: "User-agent: *\nDisallow: /taps\n", page: :forbidden)

      assert {60_000, _state} = Poller.poll(Poller.new(TestSource))
      assert %Check{result: :error, error: ":disallowed"} = last_check()
    end

    test "skips the page and keeps no robots.txt when it can't be reached" do
      serve(robots: {503, nil}, page: :forbidden)

      assert {60_000, state} = Poller.poll(Poller.new(TestSource))
      assert %Check{result: :error, error: "{:robots_txt, {:status, 503, nil}}"} = last_check()
      assert state.robots == nil
    end

    test "reuses robots.txt for a day" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")
      {_delay, state} = Poller.poll(Poller.new(TestSource))

      serve(robots: :forbidden, page: "<p>pils</p>")

      assert {120_000, _state} = Poller.poll(state)
    end

    test "fetches robots.txt again once it's a day old" do
      serve(robots: "User-agent: *\nCrawl-delay: 120\n", page: "<p>pils</p>")
      {_delay, state} = Poller.poll(Poller.new(TestSource))
      stale = %{state | robots_fetched_at: state.robots_fetched_at - @day_ms}

      serve(robots: "User-agent: *\nCrawl-delay: 300\n", page: "<p>pils</p>")

      assert {300_000, _state} = Poller.poll(stale)
    end
  end

  describe "start_link/1" do
    setup {Req.Test, :set_req_test_from_context}

    test "polls as soon as it starts" do
      serve(page: "<p>pils</p>")

      pid = start_supervised!({Poller, TestSource})
      _ = :sys.get_state(pid)

      assert %Check{result: :changed, source: "test"} = last_check()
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

      send(pid, :poll)
      _ = :sys.get_state(pid)

      assert Repo.aggregate(Check, :count) == 2
    end

    test "can run one poller per source under the same supervisor" do
      assert Poller.child_spec(TestSource).id != Poller.child_spec(OtherSource).id
    end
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
