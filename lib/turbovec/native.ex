defmodule Turbovec.Native do
  @moduledoc false

  mix_config = Mix.Project.config()
  version = mix_config[:version]
  github_url = mix_config[:source_url] || "https://github.com/youfun/turbovec_ex"

  use RustlerPrecompiled,
    otp_app: :turbovec,
    crate: "turbovec_nif",
    base_url: "#{github_url}/releases/download/v#{version}",
    version: version,
    force_build:
      System.get_env("TURBOVEC_BUILD") in ["1", "true"] or
        version == "0.1.0" or
        Version.parse!(version).pre != [],
    nif_versions: ["2.16"],
    targets: [
      "aarch64-apple-darwin",
      "x86_64-unknown-linux-gnu",
      "aarch64-unknown-linux-gnu"
    ]

  def nif_info(), do: :erlang.nif_error(:nif_not_loaded)
  def open(_dim, _bits), do: :erlang.nif_error(:nif_not_loaded)
  def add(_index, _vectors, _ids), do: :erlang.nif_error(:nif_not_loaded)
  def search(_index, _queries, _k, _allowlist), do: :erlang.nif_error(:nif_not_loaded)
  def remove(_index, _id), do: :erlang.nif_error(:nif_not_loaded)
  def contains(_index, _id), do: :erlang.nif_error(:nif_not_loaded)
  def write(_index, _path, _durable), do: :erlang.nif_error(:nif_not_loaded)
  def load(_path), do: :erlang.nif_error(:nif_not_loaded)
  def sync(_index, _path), do: :erlang.nif_error(:nif_not_loaded)
  def to_bytes(_index), do: :erlang.nif_error(:nif_not_loaded)
  def from_bytes(_bytes), do: :erlang.nif_error(:nif_not_loaded)
  def calibrate(_index, _sample), do: :erlang.nif_error(:nif_not_loaded)
  def prepare(_index), do: :erlang.nif_error(:nif_not_loaded)
  def calibration_state(_index), do: :erlang.nif_error(:nif_not_loaded)
  def len(_index), do: :erlang.nif_error(:nif_not_loaded)
  def dim(_index), do: :erlang.nif_error(:nif_not_loaded)
  def bit_width(_index), do: :erlang.nif_error(:nif_not_loaded)
end
