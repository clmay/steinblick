defmodule Steinblick.HTTP do
  @moduledoc """
  Makes every request Steinblick sends, so that all of them identify
  themselves with the same user agent. Requests from development carry a
  label in it (see `user_agent/1`), so a site can tell them apart.
  """

  @label Application.compile_env(:steinblick, [__MODULE__, :user_agent_label])
  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)
  @version Mix.Project.config()[:version]

  # The statuses that send a request elsewhere (RFC 9110, 15.4).
  @redirect_statuses [301, 302, 303, 307, 308]

  @doc """
  Fetches `url` once, without retrying, and returns the response body.

  Follows no redirect unless `:redirects` says how many to follow in a row
  (`0` by default); one more than that gives `{:error,
  %Req.TooManyRedirectsError{}}`. Following none, it returns a redirect (301,
  302, 303, 307 or 308, with a `Location`) as `{:redirect, status, url}`,
  with the address resolved against `url`.

  Returns `{:error, {:status, status, retry_after}}` for any response other
  than a 2xx, where `retry_after` is how many seconds the server's
  `Retry-After` header asks us to wait (`nil` if it sent none we can read),
  and `{:error, exception}` when no response arrives.
  """
  @spec get(String.t(), redirects: non_neg_integer()) ::
          {:ok, String.t()}
          | {:redirect, 301 | 302 | 303 | 307 | 308, String.t()}
          | {:error, {:status, pos_integer(), non_neg_integer() | nil} | Exception.t()}
  def get(url, opts \\ []) do
    redirects = Keyword.get(opts, :redirects, 0)

    req_options =
      :steinblick
      |> Application.get_env(__MODULE__, [])
      |> Keyword.get(:req_options, [])
      |> Keyword.put(:retry, false)
      |> Keyword.put(:redirect, redirects > 0)
      |> Keyword.put(:max_redirects, redirects)
      |> Keyword.put(:user_agent, user_agent(@label))

    case Req.get(url, req_options) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %Req.Response{status: status} = response}
      when status in @redirect_statuses and redirects == 0 ->
        case Req.Response.get_header(response, "location") do
          [location | _] -> {:redirect, status, url |> URI.merge(location) |> URI.to_string()}
          [] -> {:error, {:status, status, retry_after(response)}}
        end

      {:ok, %Req.Response{status: status} = response} ->
        {:error, {:status, status, retry_after(response)}}

      {:error, exception} ->
        {:error, exception}
    end
  end

  @doc """
  Returns the user agent, with `label` (such as `"dev"`) saying which
  environment requests come from, or none if `label` is `nil`. The product
  token, `steinblick`, is the same either way, so a site's robots.txt rules
  for it always apply.
  """
  @spec user_agent(String.t() | nil) :: String.t()
  def user_agent(nil), do: "steinblick/#{@version} (+https://github.com/clmay/steinblick)"

  def user_agent(label),
    do: "steinblick/#{@version} (#{label}; +https://github.com/clmay/steinblick)"

  # Retry-After is either a number of seconds or an HTTP date (RFC 9110 §10.2.3).
  defp retry_after(response) do
    case Req.Response.get_header(response, "retry-after") do
      [value | _] -> parse_retry_after(String.trim(value))
      [] -> nil
    end
  end

  defp parse_retry_after(value) do
    case Integer.parse(value) do
      {seconds, ""} when seconds >= 0 -> seconds
      _ -> seconds_until(value)
    end
  end

  defp seconds_until(http_date) do
    with [_, day, month, year, time] <-
           Regex.run(~r/^\w{3}, (\d{2}) (\w{3}) (\d{4}) (\d{2}:\d{2}:\d{2}) GMT$/, http_date),
         index when is_integer(index) <- Enum.find_index(@months, &(&1 == month)),
         month = index |> Kernel.+(1) |> Integer.to_string() |> String.pad_leading(2, "0"),
         {:ok, datetime, 0} <- DateTime.from_iso8601("#{year}-#{month}-#{day}T#{time}Z") do
      datetime |> DateTime.diff(DateTime.utc_now()) |> max(0)
    else
      _ -> nil
    end
  end
end
