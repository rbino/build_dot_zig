defmodule BuildDotZig.ZigInstaller.CommunityMirrors do
  @moduledoc false

  require Logger

  alias BuildDotZig.HTTP
  alias BuildDotZig.ZigInstaller.Minisign

  # Official Zig Software Foundation minisign public key from https://ziglang.org/download/
  @zsf_public_key "RWSGOq2NVecA2UPNdBUZykf1CCb147pkmdtYxgb3Ti+JO/wCYvhbAb/U"
  @community_mirrors_url "https://ziglang.org/download/community-mirrors.txt"
  @mirror_source "github-rbino-build_dot_zig"
  @metadata_request_timeout 30_000

  @spec download_archive(binary(), binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def download_archive(archive_filename, fallback_url, opts \\ []) do
    http_get = Keyword.get(opts, :http_get, &HTTP.get/2)
    public_key = Keyword.get(opts, :public_key, @zsf_public_key)
    shuffle? = Keyword.get(opts, :shuffle, true)

    case download_from_mirrors(archive_filename, public_key, shuffle?, http_get) do
      {:ok, archive} ->
        {:ok, archive}

      {:error, reason} ->
        download_from_fallback(reason, archive_filename, fallback_url, public_key, http_get)
    end
  end

  @spec parse_mirrors(binary()) :: [binary()]
  def parse_mirrors(body) when is_binary(body) do
    body
    |> String.split(~r/\r?\n/, trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.filter(&String.starts_with?(&1, "https://"))
    |> Enum.map(&String.trim_trailing(&1, "/"))
  end

  defp download_from_mirrors(archive_filename, public_key, shuffle?, http_get) do
    with {:ok, mirrors} <- fetch_mirrors(http_get),
         mirrors = maybe_shuffle(mirrors, shuffle?),
         {:ok, archive} <- try_mirrors(mirrors, archive_filename, public_key, http_get) do
      {:ok, archive}
    end
  end

  defp fetch_mirrors(http_get) do
    with {:ok, body} <-
           fetch_200(@community_mirrors_url, http_get, timeout: @metadata_request_timeout),
         {:ok, mirrors} <- parse_non_empty_mirrors(body) do
      {:ok, mirrors}
    end
  end

  defp parse_non_empty_mirrors(body) do
    case parse_mirrors(body) do
      [_ | _] = mirrors -> {:ok, mirrors}
      [] -> {:error, :empty_mirror_list}
    end
  end

  defp maybe_shuffle(mirrors, true), do: Enum.shuffle(mirrors)
  defp maybe_shuffle(mirrors, false), do: mirrors

  defp try_mirrors([], _archive_filename, _public_key, _http_get),
    do: {:error, :all_mirrors_failed}

  defp try_mirrors([mirror | rest], archive_filename, public_key, http_get) do
    archive_url = "#{mirror}/#{archive_filename}?source=#{@mirror_source}"
    minisig_url = "#{mirror}/#{archive_filename}.minisig?source=#{@mirror_source}"

    Logger.info("Trying Zig community mirror #{mirror}...")

    case download_and_verify(archive_url, minisig_url, archive_filename, public_key, http_get) do
      {:ok, archive} ->
        {:ok, archive}

      {:error, reason} ->
        Logger.warning(
          "Failed to download zig from mirror #{mirror} (#{inspect(reason)}), trying next mirror..."
        )

        try_mirrors(rest, archive_filename, public_key, http_get)
    end
  end

  defp download_from_fallback(reason, archive_filename, fallback_url, public_key, http_get) do
    log_fallback_reason(reason, fallback_url)
    minisig_url = "#{fallback_url}.minisig"
    download_and_verify(fallback_url, minisig_url, archive_filename, public_key, http_get)
  end

  defp log_fallback_reason(:all_mirrors_failed, fallback_url) do
    Logger.warning("All Zig community mirrors failed, falling back to #{fallback_url}")
  end

  defp log_fallback_reason(:empty_mirror_list, fallback_url) do
    Logger.warning("Zig community mirrors list was empty, falling back to #{fallback_url}")
  end

  defp log_fallback_reason(reason, fallback_url) do
    Logger.warning(
      "Could not fetch Zig community mirrors list (#{inspect(reason)}), falling back to #{fallback_url}"
    )
  end

  defp download_and_verify(archive_url, minisig_url, expected_filename, public_key, http_get) do
    with {:ok, archive} <- fetch_200(archive_url, http_get, []),
         {:ok, signature} <- fetch_200(minisig_url, http_get, timeout: @metadata_request_timeout),
         :ok <- verify_minisign(archive, signature, expected_filename, public_key) do
      {:ok, archive}
    end
  end

  defp fetch_200(url, http_get, opts) do
    case http_get.(url, opts) do
      {:ok, %{status: 200, body: body}} ->
        {:ok, body}

      {:ok, %{status: status}} ->
        {:error, {:http_status, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp verify_minisign(archive, signature, expected_filename, public_key) do
    with {:ok, trusted_comment} <- Minisign.verify(archive, signature, public_key),
         {:ok, actual_filename} <- Minisign.extract_trusted_filename(trusted_comment) do
      verify_trusted_filename(actual_filename, expected_filename)
    end
  end

  defp verify_trusted_filename(actual_filename, expected_filename) do
    if actual_filename == expected_filename do
      :ok
    else
      {:error, {:filename_mismatch, expected: expected_filename, actual: actual_filename}}
    end
  end
end
