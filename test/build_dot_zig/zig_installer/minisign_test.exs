defmodule BuildDotZig.ZigInstaller.MinisignTest do
  use ExUnit.Case, async: true

  alias BuildDotZig.ZigInstaller.Minisign

  # Independent reference test vectors from jedisct1/rust-minisign-verify (message: "test")
  @reference_pubkey "RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3"

  @reference_prehashed_sig """
  untrusted comment: signature from minisign secret key
  RUQf6LRCGA9i559r3g7V1qNyJDApGip8MfqcadIgT9CuhV3EMhHoN1mGTkUidF/z7SrlQgXdy8ofjb7bNJJylDOocrCo8KLzZwo=
  trusted comment: timestamp:1556193335\tfile:test
  y/rUw2y8/hOUYjZU71eHp/Wo1KZ40fGy2VJEDl34XMJM+TX48Ss/17u3IvIfbVR1FkZZSNCisQbuQY+bHwhEBg==
  """

  @reference_legacy_sig """
  untrusted comment: signature from minisign secret key
  RWQf6LRCGA9i59SLOFxz6NxvASXDJeRtuZykwQepbDEGt87ig1BNpWaVWuNrm73YiIiJbq71Wi+dP9eKL8OC351vwIasSSbXxwA=
  trusted comment: timestamp:1555779966\tfile:test
  QtKMXWyYcwdpZAlPF7tE2ENJkRd1ujvKjlj1m9RtHTBnZPa5WKU5uWRs5GoP5M/VqE81QFuMKI5k/SfNQUaOAA==
  """

  defp generate_keypair do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    key_id = :crypto.strong_rand_bytes(8)
    pub_b64 = Base.encode64("Ed" <> key_id <> pub)
    {pub_b64, key_id, priv}
  end

  defp sign(data, key_id, priv, opts \\ []) do
    alg = Keyword.get(opts, :alg, "ED")

    trusted_comment =
      Keyword.get(opts, :trusted_comment, "timestamp:123456\tfile:zig.tar.xz\thashed")

    newline = Keyword.get(opts, :newline, "\n")

    message =
      case alg do
        "ED" -> :crypto.hash(:blake2b, data)
        "Ed" -> data
      end

    signature = :crypto.sign(:eddsa, :none, message, [priv, :ed25519])
    global_signature = :crypto.sign(:eddsa, :none, signature <> trusted_comment, [priv, :ed25519])

    [
      "untrusted comment: signature from minisign secret key",
      Base.encode64(alg <> key_id <> signature),
      "trusted comment: " <> trusted_comment,
      Base.encode64(global_signature)
    ]
    |> Enum.join(newline)
    |> Kernel.<>(newline)
  end

  describe "verify/3" do
    test "verifies independent reference prehashed (ED) minisign fixture" do
      assert {:ok, "timestamp:1556193335\tfile:test"} =
               Minisign.verify("test", @reference_prehashed_sig, @reference_pubkey)

      assert {:error, :invalid_signature} =
               Minisign.verify("wrong", @reference_prehashed_sig, @reference_pubkey)
    end

    test "verifies independent reference legacy (Ed) minisign fixture" do
      assert {:ok, "timestamp:1555779966\tfile:test"} =
               Minisign.verify("test", @reference_legacy_sig, @reference_pubkey)

      assert {:error, :invalid_signature} =
               Minisign.verify("wrong", @reference_legacy_sig, @reference_pubkey)
    end

    test "verifies a valid prehashed (ED) signature" do
      {pub_b64, key_id, priv} = generate_keypair()
      data = "zig tarball bytes"
      trusted_comment = "timestamp:1776173777\tfile:zig-x86_64-linux-0.16.0.tar.xz\thashed"
      sig = sign(data, key_id, priv, alg: "ED", trusted_comment: trusted_comment)

      assert {:ok, ^trusted_comment} = Minisign.verify(data, sig, pub_b64)
    end

    test "verifies a valid non-prehashed (Ed) signature" do
      {pub_b64, key_id, priv} = generate_keypair()
      data = "zig tarball bytes"
      trusted_comment = "timestamp:1776173777\tfile:zig-x86_64-linux-0.16.0.tar.xz"
      sig = sign(data, key_id, priv, alg: "Ed", trusted_comment: trusted_comment)

      assert {:ok, ^trusted_comment} = Minisign.verify(data, sig, pub_b64)
    end

    test "handles CRLF line endings and missing trailing newline" do
      {pub_b64, key_id, priv} = generate_keypair()
      data = "zig tarball bytes"
      sig = sign(data, key_id, priv, newline: "\r\n") |> String.trim_trailing("\r\n")

      assert {:ok, _} = Minisign.verify(data, sig, pub_b64)
    end

    test "rejects tampered data" do
      {pub_b64, key_id, priv} = generate_keypair()
      sig = sign("original data", key_id, priv)

      assert {:error, :invalid_signature} = Minisign.verify("tampered data", sig, pub_b64)
    end

    test "rejects tampered trusted comment" do
      {pub_b64, key_id, priv} = generate_keypair()
      data = "zig tarball bytes"
      sig = sign(data, key_id, priv, trusted_comment: "file:zig-0.16.0.tar.xz")
      tampered_sig = String.replace(sig, "zig-0.16.0.tar.xz", "zig-0.17.0.tar.xz")

      assert {:error, :invalid_global_signature} = Minisign.verify(data, tampered_sig, pub_b64)
    end

    test "rejects mismatched key ID" do
      {pub_b64, _key_id, _priv} = generate_keypair()
      {_other_pub_b64, other_key_id, other_priv} = generate_keypair()
      data = "zig tarball bytes"
      sig = sign(data, other_key_id, other_priv)

      assert {:error, :key_id_mismatch} = Minisign.verify(data, sig, pub_b64)
    end

    test "rejects wrong public key with same key ID" do
      {_pub_b64, key_id, priv} = generate_keypair()
      {other_pub, _other_priv} = :crypto.generate_key(:eddsa, :ed25519)
      other_pub_b64 = Base.encode64("Ed" <> key_id <> other_pub)
      data = "zig tarball bytes"
      sig = sign(data, key_id, priv)

      assert {:error, :invalid_signature} = Minisign.verify(data, sig, other_pub_b64)
    end

    test "rejects invalid public key" do
      assert {:error, :invalid_public_key} = Minisign.verify("data", "sig", "not-a-pubkey")
    end

    test "rejects malformed signature" do
      {pub_b64, _key_id, _priv} = generate_keypair()

      assert {:error, :invalid_signature_format} = Minisign.verify("data", "garbage", pub_b64)
    end
  end

  describe "extract_trusted_filename/1" do
    test "extracts filename from ZSF trusted comment" do
      comment = "timestamp:1776173777\tfile:zig-x86_64-linux-0.16.0.tar.xz\thashed"

      assert {:ok, "zig-x86_64-linux-0.16.0.tar.xz"} =
               Minisign.extract_trusted_filename(comment)
    end

    test "returns error when file field is missing" do
      assert {:error, :missing_file_field} =
               Minisign.extract_trusted_filename("timestamp:1776173777\thashed")
    end

    test "returns error when file field is empty" do
      assert {:error, :missing_file_field} =
               Minisign.extract_trusted_filename("timestamp:1776173777\tfile:\thashed")
    end

    test "returns error when multiple file fields are present" do
      assert {:error, :multiple_file_fields} =
               Minisign.extract_trusted_filename("file:a.tar.xz\tfile:b.tar.xz")
    end
  end
end
