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
  that allow everything when the file is unavailable (any 4xx status, or more
  than five redirects, as RFC 9309 allows). Returns `{:error, reason}` when
  the file can't be reached (a server error, any other status, or no
  response); the caller must then assume nothing is allowed, and should try
  again rather than keep that answer.
  """
  @spec fetch(String.t()) :: {:ok, RobotsTxt.t()} | {:error, term()}
  def fetch(url) do
    case url |> robots_url() |> HTTP.get(redirects: @redirects) do
      {:ok, body} ->
        {:ok, RobotsTxt.parse(body)}

      {:error, {:status, status, _retry_after}} when status in 400..499 ->
        {:ok, RobotsTxt.parse("")}

      {:error, %Req.TooManyRedirectsError{}} ->
        {:ok, RobotsTxt.parse("")}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp robots_url(url) do
    uri = URI.parse(url)

    URI.to_string(%{uri | fragment: nil, path: "/robots.txt", query: nil, userinfo: nil})
  end
end
