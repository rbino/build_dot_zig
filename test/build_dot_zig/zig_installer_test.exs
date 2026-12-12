defmodule BuildDotZig.ZigInstallerTest do
  use ExUnit.Case, async: true

  alias BuildDotZig.ZigInstaller

  describe "resolve_release!/4" do
    test "uses arch-os naming for Zig >= 0.14.1" do
      assert %{
               actual_version: "0.16.0",
               archive_filename: "zig-x86_64-linux-0.16.0.tar.xz",
               fallback_url: "https://ziglang.org/download/0.16.0/zig-x86_64-linux-0.16.0.tar.xz"
             } = ZigInstaller.resolve_release!("0.16.0", "x86_64", "linux")

      assert %{
               actual_version: "0.14.1",
               archive_filename: "zig-x86_64-windows-0.14.1.zip",
               fallback_url: "https://ziglang.org/download/0.14.1/zig-x86_64-windows-0.14.1.zip"
             } = ZigInstaller.resolve_release!("0.14.1", "x86_64", "windows")
    end

    test "uses os-arch naming for Zig <= 0.14.0" do
      assert %{
               actual_version: "0.14.0",
               archive_filename: "zig-linux-x86_64-0.14.0.tar.xz",
               fallback_url: "https://ziglang.org/download/0.14.0/zig-linux-x86_64-0.14.0.tar.xz"
             } = ZigInstaller.resolve_release!("0.14.0", "x86_64", "linux")

      assert %{
               actual_version: "0.11.0",
               archive_filename: "zig-windows-x86_64-0.11.0.zip",
               fallback_url: "https://ziglang.org/download/0.11.0/zig-windows-x86_64-0.11.0.zip"
             } = ZigInstaller.resolve_release!("0.11.0", "x86_64", "windows")
    end

    test "resolves dev versions to builds fallback URL" do
      assert %{
               actual_version: "0.18.0-dev.1708+99ab0934a",
               archive_filename: "zig-x86_64-linux-0.18.0-dev.1708+99ab0934a.tar.xz",
               fallback_url:
                 "https://ziglang.org/builds/zig-x86_64-linux-0.18.0-dev.1708+99ab0934a.tar.xz"
             } = ZigInstaller.resolve_release!("0.18.0-dev.1708+99ab0934a", "x86_64", "linux")
    end

    test "resolves master via index.json" do
      index_json =
        Jason.encode!(%{
          "master" => %{
            "version" => "0.18.0-dev.1708+99ab0934a",
            "x86_64-linux" => %{
              "tarball" =>
                "https://ziglang.org/builds/zig-x86_64-linux-0.18.0-dev.1708+99ab0934a.tar.xz",
              "shasum" => "abc"
            }
          }
        })

      http_get = fn "https://ziglang.org/download/index.json", _opts ->
        {:ok, %{status: 200, body: index_json}}
      end

      assert %{
               actual_version: "0.18.0-dev.1708+99ab0934a",
               archive_filename: "zig-x86_64-linux-0.18.0-dev.1708+99ab0934a.tar.xz",
               fallback_url:
                 "https://ziglang.org/builds/zig-x86_64-linux-0.18.0-dev.1708+99ab0934a.tar.xz"
             } = ZigInstaller.resolve_release!("master", "x86_64", "linux", http_get)
    end
  end
end
