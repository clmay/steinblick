defmodule Steinblick.PollerSupervisorTest do
  use Steinblick.DataCase

  alias Steinblick.{HTTP, Poller, PollerSupervisor, TestSource}

  setup {Req.Test, :set_req_test_from_context}

  test "runs a poller for each source it's given" do
    Req.Test.stub(HTTP, fn
      %{request_path: "/robots.txt"} = conn -> Plug.Conn.send_resp(conn, 404, "")
      conn -> Plug.Conn.send_resp(conn, 200, "<p>pils</p>")
    end)

    supervisor = start_supervised!({PollerSupervisor, [TestSource]})

    assert [{{Poller, TestSource}, poller, :worker, [Poller]}] =
             Supervisor.which_children(supervisor)

    _ = :sys.get_state(poller)
  end
end
