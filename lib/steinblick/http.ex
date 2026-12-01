defmodule Steinblick.HTTP do
  @moduledoc """
  Makes every request Steinblick sends, so that all of them identify
  themselves with the same user agent.
  """

  @user_agent "steinblick/#{Mix.Project.config()[:version]} (+https://github.com/clmay/steinblick)"

  @doc """
  Fetches `url` once, without retrying, and returns the response body.

  Returns `{:error, {:status, status}}` for any response other than 200, and
  `{:error, exception}` when no response arrives.
  """
  @spec get(String.t()) :: {:ok, String.t()} | {:error, {:status, pos_integer()} | Exception.t()}
  def get(url) do
    req_options =
      :steinblick
      |> Application.get_env(__MODULE__, [])
      |> Keyword.get(:req_options, [])
      |> Keyword.put(:retry, false)
      |> Keyword.put(:user_agent, @user_agent)

    case Req.get(url, req_options) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status}} -> {:error, {:status, status}}
      {:error, exception} -> {:error, exception}
    end
  end
end
