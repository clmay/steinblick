defmodule Steinblick.HTTPTest do
  use ExUnit.Case, async: true

  alias Steinblick.HTTP

  @url "https://example.com/taps"

  describe "get/1" do
    test "returns the body on a 200 response" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 200, "<html>taps</html>"))

      assert HTTP.get(@url) == {:ok, "<html>taps</html>"}
    end

    test "returns the status as an error on a non-200 response" do
      Req.Test.stub(HTTP, &Plug.Conn.send_resp(&1, 404, "Not Found"))

      assert HTTP.get(@url) == {:error, {:status, 404}}
    end

    test "makes a single request, without retrying, on a server error" do
      Req.Test.expect(HTTP, &Plug.Conn.send_resp(&1, 503, "Service Unavailable"))

      assert HTTP.get(@url) == {:error, {:status, 503}}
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
end
