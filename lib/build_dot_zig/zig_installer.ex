defmodule BuildDotZig.ZigInstaller do
  @moduledoc false

  require Logger

  alias BuildDotZig.HTTP
  alias BuildDotZig.ZigInstaller.CommunityMirrors

  @zig_index_url "https://ziglang.org/download/index.json"
  @metadata_request_timeout 30_000

  # Zig switched binary tarball naming from zig-<os>-<arch>-<ver> to zig-<arch>-<os>-<ver> in 0.14.1
  @arch_first_min_version Version.parse!("0.14.1")

  def installed?(prefix, zig_version) do
    install_dir(prefix, zig_version)
    |> File.dir?()
  end

  def install!(prefix, zig_version) do
    arch = arch()
    os = os()
    zig_target = "#{arch}-#{os}"

    %{
      actual_version: actual_version,
      archive_filename: archive_filename,
      fallback_url: fallback_url
    } = resolve_release!(zig_version, arch, os)

    Logger.info("Downloading zig #{actual_version}...")

    archive =
      case CommunityMirrors.download_archive(archive_filename, fallback_url) do
        {:ok, archive} ->
          archive

        {:error, reason} ->
          Mix.raise("Could not download Zig archive #{archive_filename} (#{inspect(reason)})")
      end

    install_dir = install_dir(prefix, zig_version, zig_target)
    extract_archive!(archive, archive_filename, prefix, install_dir)
  end

  def install_dir(prefix, zig_version, zig_target \\ zig_target()) do
    Path.join(prefix, "zig-#{zig_target}-#{zig_version}")
    |> Path.expand()
  end

  def resolve_release!(zig_version, arch, os, http_get \\ &HTTP.get/2)

  def resolve_release!("master", arch, os, http_get) do
    resolve_release_from_index!("master", "#{arch}-#{os}", http_get)
  end

  def resolve_release!(zig_version, arch, os, http_get) when is_binary(zig_version) do
    case Version.parse(zig_version) do
      {:ok, parsed_version} ->
        archive_filename = archive_filename(zig_version, parsed_version, arch, os)
        fallback_url = ziglang_fallback_url(zig_version, parsed_version, archive_filename)

        %{
          actual_version: zig_version,
          archive_filename: archive_filename,
          fallback_url: fallback_url
        }

      :error ->
        resolve_release_from_index!(zig_version, "#{arch}-#{os}", http_get)
    end
  end

  defp archive_filename(zig_version, %Version{} = parsed_version, arch, os) do
    ext = if os == "windows", do: "zip", else: "tar.xz"

    if Version.compare(parsed_version, @arch_first_min_version) == :lt do
      "zig-#{os}-#{arch}-#{zig_version}.#{ext}"
    else
      "zig-#{arch}-#{os}-#{zig_version}.#{ext}"
    end
  end

  defp resolve_release_from_index!(zig_version, zig_target, http_get) do
    case http_get.(@zig_index_url, timeout: @metadata_request_timeout) do
      {:ok, %{status: 200, body: body}} ->
        info = Jason.decode!(body)
        actual_version = actual_version(info, zig_version)
        fallback_url = archive_url_from_index!(info, zig_version, zig_target)

        %{
          actual_version: actual_version,
          archive_filename: Path.basename(fallback_url),
          fallback_url: fallback_url
        }

      other ->
        raise_download_error!("Could not retrieve Zig download info", other)
    end
  end

  defp ziglang_fallback_url(zig_version, %Version{pre: []}, archive_filename) do
    "https://ziglang.org/download/#{zig_version}/#{archive_filename}"
  end

  defp ziglang_fallback_url(_zig_version, %Version{}, archive_filename) do
    "https://ziglang.org/builds/#{archive_filename}"
  end

  defp extract_archive!(archive, archive_filename, prefix, install_dir) do
    tmp_dir = Path.join(prefix, ".tmp-zig-#{System.unique_integer([:positive])}")
    archive_path = Path.join(tmp_dir, archive_filename)

    File.mkdir_p!(tmp_dir)

    try do
      File.write!(archive_path, archive)

      extracted_name =
        cond do
          String.ends_with?(archive_filename, ".tar.xz") ->
            extract_tar_xz(archive_path, tmp_dir)

          String.ends_with?(archive_filename, ".zip") ->
            extract_zip(archive_path, tmp_dir)

          true ->
            Mix.raise("Unsupported archive format: #{archive_filename}")
        end

      File.rename!(Path.join(tmp_dir, extracted_name), install_dir)
    after
      File.rm_rf!(tmp_dir)
    end
  end

  defp extract_tar_xz(archive_path, dest_dir) do
    {_, 0} = System.cmd("tar", ["-xf", archive_path, "-C", dest_dir])
    Path.basename(archive_path, ".tar.xz")
  end

  defp extract_zip(archive_path, dest_dir) do
    # windows needs a charlist path
    archive_path_charlist = to_charlist(archive_path)
    dest_dir_charlist = to_charlist(dest_dir)

    {:ok, _} = :zip.unzip(archive_path_charlist, cwd: dest_dir_charlist)
    Path.basename(archive_path, ".zip")
  end

  defp raise_download_error!(msg, {:ok, %{status: status, body: body}}) do
    Mix.raise("#{msg} (status #{status}, response #{body})")
  end

  defp raise_download_error!(msg, {:error, reason}) do
    Mix.raise("#{msg} (reason #{inspect(reason)})")
  end

  defp actual_version(info, "master") do
    info
    |> Map.fetch!("master")
    |> Map.fetch!("version")
  end

  defp actual_version(_info, zig_version) do
    zig_version
  end

  defp archive_url_from_index!(info, zig_version, zig_target) do
    version_map =
      Map.get(info, zig_version) ||
        Mix.raise("Version #{zig_version} not found in Zig build index")

    target_map =
      Map.get(version_map, zig_target) ||
        Mix.raise("Target #{zig_target} not found in Zig build index for version #{zig_version}")

    Map.fetch!(target_map, "tarball")
  end

  defp zig_target do
    "#{arch()}-#{os()}"
  end

  defp os do
    case :erlang.system_info(:os_type) do
      {:unix, :linux} -> "linux"
      {:unix, :darwin} -> "macos"
      {:win32, _} -> "windows"
      other -> Mix.raise("Unsupported os type: #{inspect(other)}")
    end
  end

  defp arch do
    arch =
      :erlang.system_info(:system_architecture)
      |> to_string()

    cond do
      arch =~ "x86_64" -> "x86_64"
      arch =~ "aarch64" -> "aarch64"
      # Erlang just returns "win32" for Windows, assume it's x86_64
      # TODO: what happens for Windows on ARM?
      arch == "win32" -> "x86_64"
      true -> Mix.raise("Cannot determine architecture: #{arch}")
    end
  end
end
