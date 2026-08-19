defmodule Turbovec do
  @moduledoc """
  Elixir NIF bindings for [turbovec](https://github.com/RyanCodrai/turbovec).

  This is a thin BEAM adapter over the official Rust `IdMapIndex`. The
  implementation plan is in `PLAN.md`.

  The NIF crate itself does load: `Turbovec.nif_loaded?/0` is the smoke check.
  """

  alias Turbovec.Index

  @doc "True once the Rustler crate has replaced the Elixir stubs."
  @spec nif_loaded?() :: boolean()
  def nif_loaded? do
    match?({:ok, _}, wrap_nif_info())
  end

  @doc "NIF crate version string, or `{:error, :nif_not_loaded}`."
  @spec nif_info() :: String.t() | {:error, :nif_not_loaded}
  def nif_info do
    case wrap_nif_info() do
      {:ok, info} -> info
      {:error, _} = error -> error
    end
  end

  defp wrap_nif_info do
    {:ok, Turbovec.Native.nif_info()}
  rescue
    e in ErlangError ->
      if e.original == :nif_not_loaded do
        {:error, :nif_not_loaded}
      else
        reraise(e, __STACKTRACE__)
      end
  end

  defdelegate open(opts \\ []), to: Index
  defdelegate load(path), to: Index
  defdelegate add(index, vectors, ids), to: Index
  defdelegate remove(index, id), to: Index
  defdelegate search(index, queries, opts \\ []), to: Index
  defdelegate contains?(index, id), to: Index
  defdelegate calibrate(index, sample), to: Index
  defdelegate prepare(index), to: Index
  defdelegate write(index, path, opts \\ []), to: Index
  defdelegate sync(index, path), to: Index
  defdelegate to_bytes(index), to: Index
  defdelegate from_bytes(bytes), to: Index
  defdelegate len(index), to: Index
  defdelegate dim(index), to: Index
  defdelegate bit_width(index), to: Index
  defdelegate calibration_state(index), to: Index
end
