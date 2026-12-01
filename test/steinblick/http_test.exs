defmodule Steinblick.HTTPTest do
  use ExUnit.Case, async: true

  alias Steinblick.HTTP

  @url "https://example.com/taps"

  describe "get/1" do
    test "returns the body on a 200 response" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 200, "<html>taps</html>"))

      assert HTTP.get(@url) == {:ok, "<html>taps</html>"}
    end

    test "returns the body on any 2xx response" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 203, "<p>taps</p>"))

      assert HTTP.get(@url) == {:ok, "<p>taps</p>"}
    end

    test "returns the status as an error on a non-2xx response" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 404, "Not Found"))

      assert HTTP.get(@url) == {:error, {:status, 404, nil}}
    end

    test "makes a single request, without retrying, on a server error" do
      Req.Test.expect(HTTP, &Plug.Conn.send_resp(&1, 503, "Service Unavailable"))

      assert HTTP.get(@url) == {:error, {:status, 503, nil}}
    end

    test "makes a single request, and returns where a redirect points, without following it" do
      Req.Test.expect(HTTP, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("location", "https://www.example.com/taps")
        |> Plug.Conn.send_resp(301, "")
      end)

      assert HTTP.get(@url) == {:redirect, 301, "https://www.example.com/taps"}
    end

    test "returns every redirect status, with the address resolved against the page's" do
      for status <- [301, 302, 303, 307, 308] do
        Req.Test.stub(HTTP, fn conn ->
          conn
          |> Plug.Conn.put_resp_header("location", "../draft")
          |> Plug.Conn.send_resp(status, "")
        end)

        assert HTTP.get("https://example.com/menu/taps") ==
                 {:redirect, status, "https://example.com/draft"}
      end
    end

    test "returns a redirect status with no Location as an error" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 302, ""))

      assert HTTP.get(@url) == {:error, {:status, 302, nil}}
    end

    test "returns any other 3xx as an error, Location or not" do
      for status <- [300, 304, 305] do
        Req.Test.stub(HTTP, fn conn ->
          conn
          |> Plug.Conn.put_resp_header("location", "/draft")
          |> Plug.Conn.send_resp(status, "")
        end)

        assert HTTP.get(@url) == {:error, {:status, status, nil}}
      end
    end

    test "follows up to as many redirects as asked" do
      Req.Test.stub(HTTP, fn conn ->
        case conn.request_path do
          "/moved" ->
            Plug.Conn.send_resp(conn, 200, "<p>taps</p>")

          _ ->
            conn
            |> Plug.Conn.put_resp_header("location", "/moved")
            |> Plug.Conn.send_resp(301, "")
        end
      end)

      assert HTTP.get(@url, redirects: 5) == {:ok, "<p>taps</p>"}
    end

    test "fails with too many redirects past that" do
      Req.Test.stub(HTTP, fn conn ->
        conn |> Plug.Conn.put_resp_header("location", "/again") |> Plug.Conn.send_resp(301, "")
      end)

      assert {:error, %Req.TooManyRedirectsError{}} = HTTP.get(@url, redirects: 5)
    end

    test "passes on how many seconds the server asks us to wait" do
      Req.Test.stub(HTTP, &respond_with_retry_after(&1, "120"))

      assert HTTP.get(@url) == {:error, {:status, 503, 120}}
    end

    test "counts the seconds until a date the server asks us to wait for" do
      later = DateTime.add(DateTime.utc_now(), 120)
      Req.Test.stub(HTTP, &respond_with_retry_after(&1, http_date(later)))

      assert {:error, {:status, 503, seconds}} = HTTP.get(@url)
      assert seconds in 118..120
    end

    test "waits no time when that date has already passed" do
      earlier = DateTime.add(DateTime.utc_now(), -120)
      Req.Test.stub(HTTP, &respond_with_retry_after(&1, http_date(earlier)))

      assert HTTP.get(@url) == {:error, {:status, 503, 0}}
    end

    test "ignores a wait it can't read" do
      Req.Test.stub(HTTP, &respond_with_retry_after(&1, "soon"))

      assert HTTP.get(@url) == {:error, {:status, 503, nil}}
    end

    test "returns the error when no response arrives" do
      Req.Test.stub(HTTP, &Req.Test.transport_error(&1, :econnrefused))

      assert HTTP.get(@url) == {:error, %Req.TransportError{reason: :econnrefused}}
    end

    test "requests the given address" do
      Req.Test.stub(HTTP, fn conn ->
        assert {conn.host, conn.request_path} == {"example.com", "/taps"}

        Plug.Conn.send_resp(conn, 200, "")
      end)

      HTTP.get(@url)
    end

    test "identifies itself with a user agent" do
      Req.Test.stub(HTTP, fn conn ->
        assert Plug.Conn.get_req_header(conn, "user-agent") ==
                 [
                   "steinblick/#{Mix.Project.config()[:version]} (+https://github.com/clmay/steinblick)"
                 ]

        Plug.Conn.send_resp(conn, 200, "")
      end)

      HTTP.get(@url)
    end
  end

  describe "user_agent/1" do
    test "names the version and where to learn more" do
      assert HTTP.user_agent(nil) ==
               "steinblick/#{Mix.Project.config()[:version]} (+https://github.com/clmay/steinblick)"
    end

    test "says which environment a request comes from, keeping the same product token" do
      assert HTTP.user_agent("dev") ==
               "steinblick/#{Mix.Project.config()[:version]} (dev; +https://github.com/clmay/steinblick)"
    end
  end

  defp http_date(datetime), do: Calendar.strftime(datetime, "%a, %d %b %Y %H:%M:%S GMT")

  defp respond_with_retry_after(conn, value) do
    conn
    |> Plug.Conn.put_resp_header("retry-after", value)
    |> Plug.Conn.send_resp(503, "Service Unavailable")
  end
end
