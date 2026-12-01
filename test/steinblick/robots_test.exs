defmodule Steinblick.RobotsTest do
  use ExUnit.Case, async: true

  alias Steinblick.{HTTP, Robots}

  @url "https://example.com/taps/?menu=draft"

  describe "fetch/1" do
    test "requests robots.txt at the root of the page's site" do
      Req.Test.stub(HTTP, fn conn ->
        assert {conn.scheme, conn.host, conn.request_path, conn.query_string} ==
                 {:https, "example.com", "/robots.txt", ""}

        Plug.Conn.send_resp(conn, 200, "")
      end)

      Robots.fetch(@url)
    end

    test "parses the file when there is one" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 200, "User-agent: *\nDisallow: /taps/\n"))

      assert {:ok, robots} = Robots.fetch(@url)
      refute RobotsTxt.allowed?(robots, "steinblick", @url)
    end

    test "allows everything when the site has no file" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 404, "Not Found"))

      assert {:ok, robots} = Robots.fetch(@url)
      assert RobotsTxt.allowed?(robots, "steinblick", @url)
    end

    test "allows everything when the file is gone, or forbidden to us (RFC 9309: unavailable)" do
      for status <- [401, 403, 410] do
        Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, status, ""))

        assert {:ok, robots} = Robots.fetch(@url)
        assert RobotsTxt.allowed?(robots, "steinblick", @url)
      end
    end

    test "returns the error, with how long to wait, when the server asks us to slow down" do
      Req.Test.stub(HTTP, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("retry-after", "600")
        |> Plug.Conn.send_resp(429, "Too Many Requests")
      end)

      assert Robots.fetch(@url) == {:error, {:status, 429, 600}}
    end

    test "follows a redirect to the file, even to another site, and applies it to the page's site" do
      Req.Test.stub(HTTP, fn
        %{host: "example.com", request_path: "/robots.txt"} = conn ->
          redirect(conn, "https://cdn.example.net/robots.txt")

        %{host: "cdn.example.net", request_path: "/robots.txt"} = conn ->
          Plug.Conn.send_resp(conn, 200, "User-agent: *\nDisallow: /taps/\n")
      end)

      assert {:ok, robots} = Robots.fetch(@url)
      refute RobotsTxt.allowed?(robots, "steinblick", @url)
    end

    test "follows five redirects in a row" do
      Req.Test.stub(HTTP, fn conn ->
        case conn.request_path do
          "/robots.txt" -> redirect(conn, "/hop1")
          "/hop5" -> Plug.Conn.send_resp(conn, 200, "User-agent: *\nDisallow: /taps/\n")
          "/hop" <> n -> redirect(conn, "/hop#{String.to_integer(n) + 1}")
        end
      end)

      assert {:ok, robots} = Robots.fetch(@url)
      refute RobotsTxt.allowed?(robots, "steinblick", @url)
    end

    test "allows everything after more than five redirects (RFC 9309: unavailable)" do
      Req.Test.stub(HTTP, &redirect(&1, "/robots.txt"))

      assert {:ok, robots} = Robots.fetch(@url)
      assert RobotsTxt.allowed?(robots, "steinblick", @url)
    end

    test "returns the error when the server fails, so nothing is assumed allowed" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 503, "Service Unavailable"))

      assert Robots.fetch(@url) == {:error, {:status, 503, nil}}
    end

    test "returns the error when no response arrives" do
      Req.Test.stub(HTTP, &Req.Test.transport_error(&1, :timeout))

      assert Robots.fetch(@url) == {:error, %Req.TransportError{reason: :timeout}}
    end
  end

  defp redirect(conn, location) do
    conn
    |> Plug.Conn.put_resp_header("location", location)
    |> Plug.Conn.send_resp(301, "")
  end
end
