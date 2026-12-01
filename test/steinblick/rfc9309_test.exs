defmodule Steinblick.RFC9309Test do
  @moduledoc """
  How Steinblick follows RFC 9309, the Robots Exclusion Protocol, section by
  section: each test names the requirement it checks. That robots.txt is
  fetched again once it's a day old (2.4) is tested with the poller, which
  keeps it.
  """

  use ExUnit.Case, async: true

  alias Steinblick.{HTTP, Robots}

  # The product token Steinblick matches robots.txt groups with.
  @agent "steinblick"

  defp allowed?(robots_txt, path, agent \\ @agent),
    do: robots_txt |> RobotsTxt.parse() |> Robots.allowed?(agent, "https://example.com" <> path)

  describe "2.2.1 The User-Agent Line" do
    test "the product token holds only letters, underscores and hyphens (MUST)" do
      assert @agent =~ ~r/\A[A-Za-z_-]+\z/
    end

    test "the product token is part of the User-Agent header (SHOULD)" do
      assert HTTP.user_agent(nil) =~ @agent
      assert HTTP.user_agent("dev") =~ @agent
    end

    test "groups are matched to the product token case-insensitively (MUST)" do
      refute allowed?("User-agent: SteinBlick\nDisallow: /taps\n", "/taps")
    end

    test "the rules of every group that matches are combined (MUST)" do
      robots_txt = """
      User-agent: steinblick
      Disallow: /foo
      Disallow: /bar

      User-agent: steinblick
      Disallow: /baz
      """

      for path <- ["/foo", "/bar", "/baz"], do: refute(allowed?(robots_txt, path))
    end

    test "with no group for the product token, the \"*\" group applies (MUST)" do
      robots_txt = """
      User-agent: *
      Disallow: /foo

      User-agent: BazBot
      Disallow: /baz
      """

      refute allowed?(robots_txt, "/foo")
      assert allowed?(robots_txt, "/baz")
    end

    test "with no group for the product token and no \"*\" group, no rules apply" do
      assert allowed?("User-agent: BazBot\nDisallow: /\n", "/taps")
      assert allowed?("", "/taps")
    end
  end

  describe ~s{2.2.2 The "Allow" and "Disallow" Lines} do
    test "matching starts with the first octet of the path (MUST)" do
      refute allowed?("User-agent: *\nDisallow: /taps\n", "/taps/draft")
      assert allowed?("User-agent: *\nDisallow: /taps\n", "/menu/taps")
    end

    test "matching is case-sensitive (SHOULD)" do
      assert allowed?("User-agent: *\nDisallow: /Taps\n", "/taps")
    end

    test "the most specific match, the one with the most octets, is used (MUST; 5.2)" do
      robots_txt = """
      User-Agent: foobot
      Allow: /example/page/
      Disallow: /example/page/disallowed.gif
      """

      refute allowed?(robots_txt, "/example/page/disallowed.gif", "foobot")
      assert allowed?(robots_txt, "/example/page/allowed.gif", "foobot")
    end

    test "an allow for a directory's index page doesn't allow the directory" do
      robots_txt = "User-agent: *\nDisallow: /taps/\nAllow: /taps/index.html\n"

      refute allowed?(robots_txt, "/taps/")
      assert allowed?(robots_txt, "/taps/index.html")
    end

    test "of an equivalent allow and disallow, allow is used (SHOULD)" do
      assert allowed?("User-agent: *\nDisallow: /taps\nAllow: /taps\n", "/taps")
      assert allowed?("User-agent: *\nAllow: /taps\nDisallow: /taps\n", "/taps")
    end

    test "a URI no rule matches, or in a group with no rules, is allowed" do
      assert allowed?("User-agent: *\nDisallow: /private\n", "/taps")
      assert allowed?("User-agent: steinblick\n", "/taps")
    end

    test "rules are matched against the query too" do
      robots_txt = "User-agent: *\nDisallow: /foo/bar?baz=quz\n"

      refute allowed?(robots_txt, "/foo/bar?baz=quz")
      assert allowed?(robots_txt, "/foo/bar?baz=other")
    end

    test "octets outside ASCII are percent-encoded before matching (MUST)" do
      refute allowed?("User-agent: *\nDisallow: /foo/bar/ツ\n", "/foo/bar/%E3%83%84")
      refute allowed?("User-agent: *\nDisallow: /foo/bar/%E3%83%84\n", "/foo/bar/%E3%83%84")
    end

    test "a percent-encoded unreserved octet in the URI is decoded before matching (MUST)" do
      refute allowed?("User-agent: *\nDisallow: /foo/bar/baz\n", "/foo/bar/%62%61%7A")
    end

    test "a percent-encoded reserved octet in the URI stays encoded (MUST)" do
      robots_txt = "User-agent: *\nDisallow: /foo/bar?baz=https%3A%2F%2Ffoo.bar\n"

      refute allowed?(robots_txt, "/foo/bar?baz=https%3A%2F%2Ffoo.bar")
    end

    test "rules before any user-agent line are ignored (SHOULD)" do
      assert allowed?("Disallow: /taps\n\nUser-agent: *\nDisallow: /private\n", "/taps")
    end
  end

  describe "2.2.3 Special Characters" do
    test "\"#\" starts a comment, on its own line or after a rule (MUST)" do
      refute allowed?("User-agent: * # everyone\nDisallow: /taps # not these\n", "/taps")
      assert allowed?("User-agent: *\n# Disallow: /taps\n", "/taps")
    end

    test "\"$\" marks the end of the pattern (MUST)" do
      robots_txt = "User-agent: *\nDisallow: /taps$\n"

      refute allowed?(robots_txt, "/taps")
      assert allowed?(robots_txt, "/taps/draft")
    end

    test ~s{"*" stands for any characters, "/" included (MUST)} do
      robots_txt = "User-agent: *\nDisallow: /*/draft\nDisallow: *.gif$\n"

      refute allowed?(robots_txt, "/taps/draft")
      refute allowed?(robots_txt, "/taps/menu/draft")
      refute allowed?(robots_txt, "/images/logo.gif")
      assert allowed?(robots_txt, "/images/logo.gif.html")
    end

    test "a percent-encoded special character matches it verbatim (SHOULD)" do
      robots_txt =
        "User-agent: *\nDisallow: /path/file-with-a-%2A.html\nDisallow: /path/foo-%24\n"

      refute allowed?(robots_txt, "/path/file-with-a-*.html")
      assert allowed?(robots_txt, "/path/file-with-a-b.html")
      refute allowed?(robots_txt, "/path/foo-$")
    end

    test "the example in 5.1 holds" do
      robots_txt = """
      User-Agent: *
      Disallow: *.gif$
      Disallow: /example/
      Allow: /publications/

      User-Agent: foobot
      Disallow:/
      Allow:/example/page.html
      Allow:/example/allowed.gif

      User-Agent: barbot
      User-Agent: bazbot
      Disallow: /example/page.html

      User-Agent: quxbot
      """

      refute allowed?(robots_txt, "/example/x", @agent)
      refute allowed?(robots_txt, "/a.gif", @agent)
      assert allowed?(robots_txt, "/publications/x", @agent)

      assert allowed?(robots_txt, "/example/page.html", "foobot")
      assert allowed?(robots_txt, "/example/allowed.gif", "foobot")
      refute allowed?(robots_txt, "/other", "foobot")

      refute allowed?(robots_txt, "/example/page.html", "barbot")
      refute allowed?(robots_txt, "/example/page.html", "bazbot")
      assert allowed?(robots_txt, "/other", "bazbot")

      assert allowed?(robots_txt, "/example/page.html", "quxbot")
    end
  end

  describe "2.2.4 Other Records" do
    test "other records, such as Sitemap and Crawl-delay, don't end a group (MUST)" do
      robots_txt = """
      User-agent: steinblick
      Sitemap: https://example.com/sitemap.xml
      Crawl-delay: 120
      Disallow: /taps
      """

      refute allowed?(robots_txt, "/taps")
      assert robots_txt |> RobotsTxt.parse() |> Steinblick.Poller.delay() == 120_000
    end
  end

  describe "2.3 Access Method" do
    test "robots.txt is fetched from the top of the page's scheme and authority, port included" do
      Req.Test.stub(HTTP, fn conn ->
        assert {conn.scheme, conn.host, conn.port, conn.request_path} ==
                 {:http, "example.com", 8080, "/robots.txt"}

        Plug.Conn.send_resp(conn, 200, "")
      end)

      assert {:ok, _robots} = Robots.fetch("http://example.com:8080/taps/?menu=draft")
    end
  end

  describe "2.3.1.1 Successful Access" do
    test "a file downloaded with any 2xx status is followed (MUST)" do
      for status <- [200, 203] do
        Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, status, "User-agent: *\nDisallow: /taps\n"))

        assert {:ok, robots} = Robots.fetch("https://example.com/taps")
        refute Robots.allowed?(robots, @agent, "https://example.com/taps")
      end
    end

    test "an empty file downloaded with 204 No Content allows everything" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 204, ""))

      assert {:ok, robots} = Robots.fetch("https://example.com/taps")
      assert Robots.allowed?(robots, @agent, "https://example.com/taps")
    end
  end

  describe "2.3.1.2 Redirects" do
    test "up to five redirects are followed, even to another authority, and the file applies to the first (SHOULD, MUST)" do
      Req.Test.stub(HTTP, fn conn ->
        case {conn.host, conn.request_path} do
          {"example.com", "/robots.txt"} ->
            redirect(conn, "https://cdn.example.net/1")

          {"cdn.example.net", "/5"} ->
            Plug.Conn.send_resp(conn, 200, "User-agent: *\nDisallow: /taps\n")

          {"cdn.example.net", "/" <> n} ->
            redirect(conn, "/#{String.to_integer(n) + 1}")
        end
      end)

      assert {:ok, robots} = Robots.fetch("https://example.com/taps")
      refute Robots.allowed?(robots, @agent, "https://example.com/taps")
    end

    test "a redirect that can't be followed, with no Location, makes the file unreachable" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 302, ""))

      assert Robots.fetch("https://example.com/taps") == {:error, {:status, 302, nil}}
    end

    test "a 3xx that isn't a redirect, Location or not, makes the file unreachable" do
      Req.Test.stub(HTTP, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("location", "/elsewhere")
        |> Plug.Conn.send_resp(300, "")
      end)

      assert Robots.fetch("https://example.com/taps") == {:error, {:status, 300, nil}}
    end

    test "more than five redirects make the file unavailable (MAY)" do
      Req.Test.stub(HTTP, &redirect(&1, "/robots.txt"))

      assert {:ok, robots} = Robots.fetch("https://example.com/taps")
      assert Robots.allowed?(robots, @agent, "https://example.com/taps")
    end
  end

  describe "2.3.1.3 \"Unavailable\" Status" do
    test "a 4xx status makes the file unavailable, so anything may be fetched (MAY)" do
      for status <- [400, 401, 403, 404, 410] do
        Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, status, ""))

        assert {:ok, robots} = Robots.fetch("https://example.com/taps")
        assert Robots.allowed?(robots, @agent, "https://example.com/taps")
      end
    end

    test "except 429, which asks us to slow down: nothing is fetched until robots.txt can be" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 429, ""))

      assert {:error, {:status, 429, nil}} = Robots.fetch("https://example.com/taps")
    end
  end

  describe "2.3.1.4 \"Unreachable\" Status" do
    test "a server error or no response leaves the file undefined, so nothing may be fetched (MUST)" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 503, ""))
      assert {:error, {:status, 503, nil}} = Robots.fetch("https://example.com/taps")

      Req.Test.stub(HTTP, &Req.Test.transport_error(&1, :econnrefused))
      assert {:error, %Req.TransportError{}} = Robots.fetch("https://example.com/taps")
    end
  end

  describe "2.3.1.5 Parsing Errors" do
    test "each line is parsed, and the parseable rules are used (MUST)" do
      robots_txt = """
      User-agent: steinblick
      this line means nothing
      Disallow: /
      Allow: /taps
      """

      assert allowed?(robots_txt, "/taps")
      refute allowed?(robots_txt, "/menu")
    end
  end

  describe "2.5 Limits" do
    test "parses at least 500 KiB of the file (MUST), and no more (SHOULD impose a limit)" do
      padding = String.duplicate("# padding\n", 51_100)
      within = "User-agent: *\n" <> padding <> "Disallow: /within\n"
      beyond = within <> String.duplicate("# padding\n", 1000) <> "Disallow: /beyond\n"

      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 200, beyond))

      assert byte_size(within) < 500 * 1024
      assert byte_size(beyond) > 500 * 1024
      assert {:ok, robots} = Robots.fetch("https://example.com/taps")
      refute Robots.allowed?(robots, @agent, "https://example.com/within")
      assert Robots.allowed?(robots, @agent, "https://example.com/beyond")
    end
  end

  defp redirect(conn, location) do
    conn
    |> Plug.Conn.put_resp_header("location", location)
    |> Plug.Conn.send_resp(302, "")
  end
end
