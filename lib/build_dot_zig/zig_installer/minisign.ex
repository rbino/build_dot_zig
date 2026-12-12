defmodule BuildDotZig.ZigInstaller.Minisign do
  @moduledoc false

  @doc """
  Verifies a minisign signature against `data` and a base64-encoded minisign `public_key`.

  Returns `{:ok, trusted_comment}` if the signature and global signature are valid,
  or `{:error, reason}` otherwise.
  """
  @spec verify(binary(), binary(), binary()) :: {:ok, binary()} | {:error, term()}
  def verify(data, signature_content, public_key_b64)
      when is_binary(data) and is_binary(signature_content) and is_binary(public_key_b64) do
    with {:ok, pub_key_id, public_key} <- parse_public_key(public_key_b64),
         {:ok, sig_alg, sig_key_id, signature, trusted_comment, global_signature} <-
           parse_signature(signature_content),
         :ok <- verify_key_id(pub_key_id, sig_key_id),
         :ok <- verify_data_signature(sig_alg, data, signature, public_key),
         :ok <- verify_global_signature(signature, trusted_comment, global_signature, public_key) do
      {:ok, trusted_comment}
    end
  end

  @doc """
  Extracts the `file:` field from a minisign trusted comment.

  Trusted comments from the Zig Software Foundation contain tab-separated fields, e.g.:
  `timestamp:1776173777\\tfile:zig-x86_64-linux-0.16.0.tar.xz\\thashed`
  """
  @spec extract_trusted_filename(binary()) ::
          {:ok, binary()} | {:error, :missing_file_field | :multiple_file_fields}
  def extract_trusted_filename(trusted_comment) when is_binary(trusted_comment) do
    files =
      trusted_comment
      |> String.split("\t")
      |> Enum.flat_map(fn
        "file:" <> filename when filename != "" -> [filename]
        _ -> []
      end)

    case files do
      [filename] -> {:ok, filename}
      [] -> {:error, :missing_file_field}
      _ -> {:error, :multiple_file_fields}
    end
  end

  defp parse_public_key(public_key_b64) do
    case public_key_b64 |> String.trim() |> Base.decode64() do
      {:ok, <<"Ed", key_id::binary-size(8), public_key::binary-size(32)>>} ->
        {:ok, key_id, public_key}

      _ ->
        {:error, :invalid_public_key}
    end
  end

  defp parse_signature(signature_content) do
    with {:ok, sig_b64, trusted_comment, global_b64} <- split_signature_lines(signature_content),
         {:ok, sig_alg, key_id, signature} <- decode_signature(sig_b64),
         {:ok, global_signature} <- decode_global_signature(global_b64) do
      {:ok, sig_alg, key_id, signature, trusted_comment, global_signature}
    end
  end

  defp split_signature_lines(signature_content) do
    case String.split(signature_content, ~r/\r?\n/, trim: true) do
      ["untrusted comment: " <> _, sig_b64, "trusted comment: " <> trusted_comment, global_b64] ->
        {:ok, sig_b64, trusted_comment, global_b64}

      _ ->
        {:error, :invalid_signature_format}
    end
  end

  defp decode_signature(sig_b64) do
    case Base.decode64(sig_b64) do
      {:ok, <<sig_alg::binary-size(2), key_id::binary-size(8), signature::binary-size(64)>>}
      when sig_alg in ["Ed", "ED"] ->
        {:ok, sig_alg, key_id, signature}

      _ ->
        {:error, :invalid_signature_format}
    end
  end

  defp decode_global_signature(global_b64) do
    case Base.decode64(global_b64) do
      {:ok, <<global_signature::binary-size(64)>>} ->
        {:ok, global_signature}

      _ ->
        {:error, :invalid_signature_format}
    end
  end

  defp verify_key_id(pub_key_id, sig_key_id) do
    if pub_key_id == sig_key_id do
      :ok
    else
      {:error, :key_id_mismatch}
    end
  end

  defp verify_data_signature("ED", data, signature, public_key) do
    digest = :crypto.hash(:blake2b, data)
    verify_ed25519(digest, signature, public_key, :invalid_signature)
  end

  defp verify_data_signature("Ed", data, signature, public_key) do
    verify_ed25519(data, signature, public_key, :invalid_signature)
  end

  defp verify_global_signature(signature, trusted_comment, global_signature, public_key) do
    verify_ed25519(
      signature <> trusted_comment,
      global_signature,
      public_key,
      :invalid_global_signature
    )
  end

  defp verify_ed25519(message, signature, public_key, error_reason) do
    if :crypto.verify(:eddsa, :none, message, signature, [public_key, :ed25519]) do
      :ok
    else
      {:error, error_reason}
    end
  end
end
