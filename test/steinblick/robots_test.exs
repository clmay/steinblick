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

    test "returns the error when the server fails, so nothing is assumed allowed" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 503, "Service Unavailable"))

      assert Robots.fetch(@url) == {:error, {:status, 503, nil}}
    end

    test "returns the error when no response arrives" do
      Req.Test.stub(HTTP, &Req.Test.transport_error(&1, :timeout))

      assert Robots.fetch(@url) == {:error, %Req.TransportError{reason: :timeout}}
    end
  end
end
