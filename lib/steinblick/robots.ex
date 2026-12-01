defmodule Steinblick.Robots do
  @moduledoc """
  Reads a site's robots.txt, following RFC 9309.
  """

  alias Steinblick.HTTP

  @redirects 5

  @doc """
  Fetches the robots.txt for the site `url` belongs to.

  Follows up to five redirects in a row, even to another site, and applies
  the file it finds to the page's site, as RFC 9309 says.

  Returns `{:ok, robots}` when the site answers: the parsed file, or rules
  that allow everything when the file is unavailable (a 4xx status other than
  429, or more than five redirects, as RFC 9309 allows). Returns
  `{:error, reason}` when the file can't be reached: the server asked us to
  slow down (429), the server failed, or no response came. The caller must
  then assume nothing is allowed, and should try again, after any
  `Retry-After` the reason carries, rather than keep that answer.
  """
  @spec fetch(String.t()) :: {:ok, RobotsTxt.t()} | {:error, term()}
  def fetch(url) do
    case url |> robots_url() |> HTTP.get(redirects: @redirects) do
      # 2xx: the file (2.3.1.1).
      {:ok, body} ->
        {:ok, RobotsTxt.parse(body)}

      # 3xx: more than five redirects make the file unavailable (2.3.1.2).
      {:error, %Req.TooManyRedirectsError{}} ->
        {:ok, RobotsTxt.parse("")}

      # 3xx that couldn't be followed: no file, and not unavailable either.
      {:error, {:status, status, _retry_after}} = error when status in 300..399 ->
        error

      # 429: the server asks us to slow down, so nothing is fetched until it's read.
      {:error, {:status, 429, _retry_after}} = error ->
        error

      # Any other 4xx: unavailable, so anything may be fetched (2.3.1.3).
      {:error, {:status, status, _retry_after}} when status in 400..499 ->
        {:ok, RobotsTxt.parse("")}

      # 5xx: unreachable, so nothing may be fetched (2.3.1.4).
      {:error, {:status, status, _retry_after}} = error when status in 500..599 ->
        error

      # No response, or any other status: unreachable too.
      {:error, _reason} = error ->
        error
    end
  end

  defp robots_url(url) do
    uri = URI.parse(url)

    URI.to_string(%{uri | fragment: nil, path: "/robots.txt", query: nil, userinfo: nil})
  end
end
