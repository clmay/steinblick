defmodule Steinblick.Robots do
  @moduledoc """
  Reads a site's robots.txt, following RFC 9309.
  """

  alias Steinblick.HTTP

  defguardp is_hex(char) when char in ?0..?9 or char in ?A..?F or char in ?a..?f

  @redirects 5
  @parse_limit 500 * 1024

  @doc """
  Fetches the robots.txt for the site `url` belongs to.

  Follows up to five redirects in a row, even to another site, and applies
  the file it finds to the page's site, as RFC 9309 says. Parses the first
  500 KiB of the file, and ignores the rest.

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
        {:ok, body |> limit() |> RobotsTxt.parse()}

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

  @doc """
  Returns whether `agent`, a product token, may fetch `url` by `robots`, as
  RFC 9309 says.

  The rules come from every group for `agent`, matched case-insensitively, or
  if there are none, from every group for `*`. The longest rule that matches
  the URL's path and query decides, and of an allow and a disallow as long,
  the allow. A URL no rule matches is allowed.

  The URL is normalized first: a percent-encoded unreserved character is
  decoded, any other percent-encoding is uppercased, and a byte outside ASCII,
  or a literal `*` or `$`, is percent-encoded.
  """
  @spec allowed?(RobotsTxt.t(), String.t(), String.t()) :: boolean()
  def allowed?(%RobotsTxt{groups: groups}, agent, url) do
    path = target(url)

    groups
    |> groups_for(agent)
    |> Enum.flat_map(& &1.rules)
    |> Enum.filter(&(&1.escaped != "" and RobotsTxt.Pattern.match?(path, &1.escaped)))
    |> Enum.max_by(&{byte_size(&1.escaped), &1.action == :allow}, fn -> nil end)
    |> case do
      nil -> true
      rule -> rule.action == :allow
    end
  end

  defp groups_for(groups, agent) do
    case Enum.filter(
           groups,
           &Enum.any?(&1.user_agents, fn ua -> token(ua) == agent_token(agent) end)
         ) do
      [] -> Enum.filter(groups, &Enum.any?(&1.user_agents, fn ua -> String.trim(ua) == "*" end))
      specific -> specific
    end
  end

  # The product token a user-agent line names: its leading letters,
  # underscores and hyphens, compared case-insensitively.
  defp token(user_agent) do
    [token] = Regex.run(~r/\A\s*[A-Za-z_-]*/, user_agent)
    token |> String.trim() |> String.downcase()
  end

  defp agent_token(agent), do: String.downcase(agent)

  defp target(url) do
    uri = URI.parse(url)
    path = if uri.path in [nil, ""], do: "/", else: uri.path
    query = if uri.query, do: "?" <> uri.query, else: ""
    normalize(path <> query, [])
  end

  defp normalize(<<"%", a, b, rest::binary>>, acc) when is_hex(a) and is_hex(b) do
    byte = String.to_integer(<<a, b>>, 16)

    if unreserved?(byte),
      do: normalize(rest, [byte | acc]),
      else: normalize(rest, [percent(byte) | acc])
  end

  defp normalize(<<byte, rest::binary>>, acc) when byte >= 0x80 or byte in [?*, ?$],
    do: normalize(rest, [percent(byte) | acc])

  defp normalize(<<byte, rest::binary>>, acc), do: normalize(rest, [byte | acc])
  defp normalize(<<>>, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp unreserved?(byte),
    do: byte in ?A..?Z or byte in ?a..?z or byte in ?0..?9 or byte in [?-, ?., ?_, ?~]

  defp percent(byte), do: "%" <> (byte |> Integer.to_string(16) |> String.pad_leading(2, "0"))

  # Cuts the file at the last whole line within the limit.
  defp limit(body) when byte_size(body) <= @parse_limit, do: body

  defp limit(body) do
    head = binary_part(body, 0, @parse_limit)

    case :binary.matches(head, "\n") do
      [] -> ""
      matches -> binary_part(head, 0, matches |> List.last() |> elem(0))
    end
  end

  defp robots_url(url) do
    uri = URI.parse(url)

    URI.to_string(%{uri | fragment: nil, path: "/robots.txt", query: nil, userinfo: nil})
  end
end
