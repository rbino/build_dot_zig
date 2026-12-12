defmodule BuildDotZig.ZigInstaller.CommunityMirrorsTest do
  use ExUnit.Case, async: true

  alias BuildDotZig.ZigInstaller.CommunityMirrors

  defp generate_keypair do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    key_id = :crypto.strong_rand_bytes(8)
    pub_b64 = Base.encode64("Ed" <> key_id <> pub)
    {pub_b64, key_id, priv}
  end

  defp sign(data, key_id, priv, filename) do
    trusted_comment = "timestamp:1776173777\tfile:#{filename}\thashed"
    digest = :crypto.hash(:blake2b, data)
    signature = :crypto.sign(:eddsa, :none, digest, [priv, :ed25519])
    global_signature = :crypto.sign(:eddsa, :none, signature <> trusted_comment, [priv, :ed25519])

    [
      "untrusted comment: signature from minisign secret key",
      Base.encode64("ED" <> key_id <> signature),
      "trusted comment: " <> trusted_comment,
      Base.encode64(global_signature)
    ]
    |> Enum.join("\n")
    |> Kernel.<>("\n")
  end

  defp record_requests(fun) do
    test_pid = self()

    fn url, opts ->
      send(test_pid, {:http_get, url})
      fun.(url, opts)
    end
  end

  defp flush_requests do
    receive do
      {:http_get, url} -> [url | flush_requests()]
    after
      0 -> []
    end
  end

  describe "parse_mirrors/1" do
    test "parses https mirrors, trims trailing slashes, and ignores invalid lines" do
      body = """
      https://mirror1.example/zig
      https://mirror2.example/zig/
      http://insecure.example/zig

      not-a-url
      """

      assert CommunityMirrors.parse_mirrors(body) == [
               "https://mirror1.example/zig",
               "https://mirror2.example/zig"
             ]
    end
  end

  describe "download_archive/3" do
    test "downloads and verifies archive from community mirror" do
      {pub_b64, key_id, priv} = generate_keypair()
      filename = "zig-x86_64-linux-0.16.0.tar.xz"
      fallback_url = "https://ziglang.org/download/0.16.0/#{filename}"
      archive_url = "https://mirror1.example/zig/#{filename}?source=github-rbino-build_dot_zig"

      minisig_url =
        "https://mirror1.example/zig/#{filename}.minisig?source=github-rbino-build_dot_zig"

      archive = "valid zig archive"
      sig = sign(archive, key_id, priv, filename)
      mirrors_txt = "https://mirror1.example/zig\n"

      http_get =
        record_requests(fn url, _opts ->
          case url do
            "https://ziglang.org/download/community-mirrors.txt" ->
              {:ok, %{status: 200, body: mirrors_txt}}

            ^archive_url ->
              {:ok, %{status: 200, body: archive}}

            ^minisig_url ->
              {:ok, %{status: 200, body: sig}}
          end
        end)

      assert {:ok, ^archive} =
               CommunityMirrors.download_archive(
                 filename,
                 fallback_url,
                 http_get: http_get,
                 public_key: pub_b64,
                 shuffle: false
               )

      assert flush_requests() == [
               "https://ziglang.org/download/community-mirrors.txt",
               "https://mirror1.example/zig/#{filename}?source=github-rbino-build_dot_zig",
               "https://mirror1.example/zig/#{filename}.minisig?source=github-rbino-build_dot_zig"
             ]
    end

    test "skips failing, tampered, and downgrade-attack mirrors and succeeds on next mirror" do
      {pub_b64, key_id, priv} = generate_keypair()
      filename = "zig-x86_64-linux-0.16.0.tar.xz"
      fallback_url = "https://ziglang.org/download/0.16.0/#{filename}"
      good_archive = "good zig archive"
      good_sig = sign(good_archive, key_id, priv, filename)

      old_archive = "older zig archive"
      # Valid signature from ZSF, but for a different (older) tarball filename!
      downgrade_sig = sign(old_archive, key_id, priv, "zig-x86_64-linux-0.15.1.tar.xz")

      mirrors_txt = """
      https://down.example/zig
      https://tampered.example/zig
      https://downgrade.example/zig
      https://good.example/zig
      """

      http_get =
        record_requests(fn url, _opts ->
          cond do
            url == "https://ziglang.org/download/community-mirrors.txt" ->
              {:ok, %{status: 200, body: mirrors_txt}}

            String.starts_with?(url, "https://down.example/") ->
              {:ok, %{status: 503, body: "unavailable"}}

            String.starts_with?(url, "https://tampered.example/") and
                String.contains?(url, ".minisig") ->
              {:ok, %{status: 200, body: good_sig}}

            String.starts_with?(url, "https://tampered.example/") ->
              {:ok, %{status: 200, body: "malicious bytes"}}

            String.starts_with?(url, "https://downgrade.example/") and
                String.contains?(url, ".minisig") ->
              {:ok, %{status: 200, body: downgrade_sig}}

            String.starts_with?(url, "https://downgrade.example/") ->
              {:ok, %{status: 200, body: old_archive}}

            String.starts_with?(url, "https://good.example/") and
                String.contains?(url, ".minisig") ->
              {:ok, %{status: 200, body: good_sig}}

            String.starts_with?(url, "https://good.example/") ->
              {:ok, %{status: 200, body: good_archive}}
          end
        end)

      assert {:ok, ^good_archive} =
               CommunityMirrors.download_archive(
                 filename,
                 fallback_url,
                 http_get: http_get,
                 public_key: pub_b64,
                 shuffle: false
               )

      assert flush_requests() == [
               "https://ziglang.org/download/community-mirrors.txt",
               "https://down.example/zig/#{filename}?source=github-rbino-build_dot_zig",
               "https://tampered.example/zig/#{filename}?source=github-rbino-build_dot_zig",
               "https://tampered.example/zig/#{filename}.minisig?source=github-rbino-build_dot_zig",
               "https://downgrade.example/zig/#{filename}?source=github-rbino-build_dot_zig",
               "https://downgrade.example/zig/#{filename}.minisig?source=github-rbino-build_dot_zig",
               "https://good.example/zig/#{filename}?source=github-rbino-build_dot_zig",
               "https://good.example/zig/#{filename}.minisig?source=github-rbino-build_dot_zig"
             ]
    end

    test "falls back to ziglang.org when all mirrors fail" do
      {pub_b64, key_id, priv} = generate_keypair()
      filename = "zig-x86_64-linux-0.16.0.tar.xz"
      fallback_url = "https://ziglang.org/download/0.16.0/#{filename}"
      fallback_minisig_url = "#{fallback_url}.minisig"
      archive = "ziglang archive"
      sig = sign(archive, key_id, priv, filename)

      http_get =
        record_requests(fn url, _opts ->
          case url do
            "https://ziglang.org/download/community-mirrors.txt" ->
              {:ok, %{status: 200, body: "https://down.example/zig\n"}}

            "https://down.example/" <> _ ->
              {:error, :timeout}

            ^fallback_url ->
              {:ok, %{status: 200, body: archive}}

            ^fallback_minisig_url ->
              {:ok, %{status: 200, body: sig}}
          end
        end)

      assert {:ok, ^archive} =
               CommunityMirrors.download_archive(
                 filename,
                 fallback_url,
                 http_get: http_get,
                 public_key: pub_b64,
                 shuffle: false
               )

      assert flush_requests() == [
               "https://ziglang.org/download/community-mirrors.txt",
               "https://down.example/zig/#{filename}?source=github-rbino-build_dot_zig",
               fallback_url,
               "#{fallback_url}.minisig"
             ]
    end

    test "falls back to ziglang.org when community-mirrors.txt fetch fails" do
      {pub_b64, key_id, priv} = generate_keypair()
      filename = "zig-x86_64-linux-0.16.0.tar.xz"
      fallback_url = "https://ziglang.org/download/0.16.0/#{filename}"
      fallback_minisig_url = "#{fallback_url}.minisig"
      archive = "ziglang archive"
      sig = sign(archive, key_id, priv, filename)

      http_get =
        record_requests(fn url, _opts ->
          case url do
            "https://ziglang.org/download/community-mirrors.txt" ->
              {:ok, %{status: 503, body: "down"}}

            ^fallback_url ->
              {:ok, %{status: 200, body: archive}}

            ^fallback_minisig_url ->
              {:ok, %{status: 200, body: sig}}
          end
        end)

      assert {:ok, ^archive} =
               CommunityMirrors.download_archive(
                 filename,
                 fallback_url,
                 http_get: http_get,
                 public_key: pub_b64,
                 shuffle: false
               )

      assert flush_requests() == [
               "https://ziglang.org/download/community-mirrors.txt",
               fallback_url,
               "#{fallback_url}.minisig"
             ]
    end

    test "returns error when both mirrors and ziglang.org fallback fail" do
      {pub_b64, _key_id, _priv} = generate_keypair()
      filename = "zig-x86_64-linux-0.16.0.tar.xz"
      fallback_url = "https://ziglang.org/download/0.16.0/#{filename}"

      http_get = record_requests(fn _url, _opts -> {:error, :econnrefused} end)

      assert {:error, :econnrefused} =
               CommunityMirrors.download_archive(
                 filename,
                 fallback_url,
                 http_get: http_get,
                 public_key: pub_b64,
                 shuffle: false
               )

      assert flush_requests() == [
               "https://ziglang.org/download/community-mirrors.txt",
               fallback_url
             ]
    end
  end
end
