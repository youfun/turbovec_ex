defmodule Turbovec.Index do
  @moduledoc """
  Process-safe handle around a turbovec `IdMapIndex`.

  Public handle around a turbovec `IdMapIndex`. Persistence, calibration,
  and metadata live here; `Turbovec.Store` is the OTP owner that keeps
  the resource alive.
  """

  @type t :: reference()
  @type f32_matrix :: binary()
  @type u64_ids :: binary() | [non_neg_integer()]
  @type error :: {:error, term()}

  @max_u64 0xFFFF_FFFF_FFFF_FFFF
  @max_dim 16_384
  @default_bits 4
  @default_k 10

  @doc """
  Open an empty index.

  Options:

    * `:dim` — positive multiple of 8, at most 16384. Omit to infer on first `add/3`.
    * `:bits` — `2`, `3`, or `4`. Defaults to `4`.
  """
  @spec open(keyword()) :: {:ok, t()} | error()
  def open(opts \\ [])

  def open(opts) when is_list(opts) do
    opts = keyword!(opts, [:dim, :bits], "open/1")
    dim = Keyword.get(opts, :dim)
    bits = Keyword.get(opts, :bits, @default_bits)

    with :ok <- validate_open_dim(dim),
         :ok <- validate_bits(bits) do
      Turbovec.Native.open(dim, bits)
    end
  end

  def open(opts) do
    raise ArgumentError, "open/1 expects a keyword list, got: #{inspect(opts)}"
  end

  @spec load(Path.t()) :: {:ok, t()} | error()
  def load(path) when is_binary(path) do
    Turbovec.Native.load(path)
  end

  def load(path) do
    raise ArgumentError, "load/1 expects a path binary, got: #{inspect(path)}"
  end

  @spec add(t(), f32_matrix(), u64_ids()) :: :ok | error()
  def add(index, vectors, ids)
      when is_reference(index) and is_binary(vectors) and
             (is_binary(ids) or is_list(ids)) do
    with {:ok, ids} <- encode_ids(ids) do
      Turbovec.Native.add(index, vectors, ids)
    end
  end

  def add(index, vectors, ids) do
    raise ArgumentError,
          "add/3 expects an index reference, f32le binary, and ids binary or list, got: " <>
            "#{inspect(index)}, #{inspect(vectors)}, #{inspect(ids)}"
  end

  @spec remove(t(), non_neg_integer()) :: boolean() | error()
  def remove(index, id) when is_reference(index) and is_integer(id) and id >= 0 do
    with {:ok, id} <- validate_id(id) do
      Turbovec.Native.remove(index, id)
    end
  end

  def remove(index, id) do
    raise ArgumentError,
          "remove/2 expects an index reference and a non-negative integer id, got: " <>
            "#{inspect(index)}, #{inspect(id)}"
  end

  @spec search(t(), f32_matrix(), keyword()) :: {:ok, map()} | error()
  def search(index, queries, opts \\ [])

  def search(index, queries, opts)
      when is_reference(index) and is_binary(queries) and is_list(opts) do
    opts = keyword!(opts, [:k, :allowlist], "search/3")

    with {:ok, k} <- validate_k(Keyword.get(opts, :k, @default_k)) do
      if Turbovec.Native.dim(index) == nil do
        {:ok, %{scores: <<>>, ids: <<>>, nq: 0, k: 0}}
      else
        with {:ok, allowlist} <- encode_allowlist(Keyword.get(opts, :allowlist)) do
          Turbovec.Native.search(index, queries, k, allowlist)
        end
      end
    end
  end

  def search(index, queries, opts) do
    raise ArgumentError,
          "search/3 expects an index reference, f32le binary, and keyword options, got: " <>
            "#{inspect(index)}, #{inspect(queries)}, #{inspect(opts)}"
  end

  @spec contains?(t(), non_neg_integer()) :: boolean() | error()
  def contains?(index, id) when is_reference(index) and is_integer(id) and id >= 0 do
    with {:ok, id} <- validate_id(id) do
      Turbovec.Native.contains(index, id)
    end
  end

  def contains?(index, id) do
    raise ArgumentError,
          "contains?/2 expects an index reference and a non-negative integer id, got: " <>
            "#{inspect(index)}, #{inspect(id)}"
  end

  @spec calibrate(t(), f32_matrix()) :: :ok | error()
  def calibrate(index, sample) when is_reference(index) and is_binary(sample) do
    Turbovec.Native.calibrate(index, sample)
  end

  def calibrate(index, sample) do
    raise ArgumentError,
          "calibrate/2 expects an index reference and an f32le binary, got: " <>
            "#{inspect(index)}, #{inspect(sample)}"
  end

  @spec prepare(t()) :: :ok | error()
  def prepare(index) when is_reference(index) do
    Turbovec.Native.prepare(index)
  end

  def prepare(index) do
    raise ArgumentError, "prepare/1 expects an index reference, got: #{inspect(index)}"
  end

  @spec write(t(), Path.t(), keyword()) :: :ok | error()
  def write(index, path, opts \\ [])

  def write(index, path, opts)
      when is_reference(index) and is_binary(path) and is_list(opts) do
    opts = keyword!(opts, [:durable], "write/3")
    durable = Keyword.get(opts, :durable, true)

    unless is_boolean(durable) do
      raise ArgumentError, "write/3 :durable must be a boolean, got: #{inspect(durable)}"
    end

    Turbovec.Native.write(index, path, durable)
  end

  def write(index, path, opts) do
    raise ArgumentError,
          "write/3 expects an index reference, path binary, and keyword options, got: " <>
            "#{inspect(index)}, #{inspect(path)}, #{inspect(opts)}"
  end

  @spec sync(t(), Path.t()) :: :ok | error()
  def sync(index, path) when is_reference(index) and is_binary(path) do
    Turbovec.Native.sync(index, path)
  end

  def sync(index, path) do
    raise ArgumentError,
          "sync/2 expects an index reference and a path binary, got: " <>
            "#{inspect(index)}, #{inspect(path)}"
  end

  @spec to_bytes(t()) :: {:ok, binary()} | error()
  def to_bytes(index) when is_reference(index) do
    Turbovec.Native.to_bytes(index)
  end

  def to_bytes(index) do
    raise ArgumentError, "to_bytes/1 expects an index reference, got: #{inspect(index)}"
  end

  @spec from_bytes(binary()) :: {:ok, t()} | error()
  def from_bytes(bytes) when is_binary(bytes) do
    Turbovec.Native.from_bytes(bytes)
  end

  def from_bytes(bytes) do
    raise ArgumentError, "from_bytes/1 expects a binary snapshot, got: #{inspect(bytes)}"
  end

  @spec len(t()) :: non_neg_integer() | error()
  def len(index) when is_reference(index) do
    Turbovec.Native.len(index)
  end

  def len(index) do
    raise ArgumentError, "len/1 expects an index reference, got: #{inspect(index)}"
  end

  @spec dim(t()) :: non_neg_integer() | nil | error()
  def dim(index) when is_reference(index) do
    Turbovec.Native.dim(index)
  end

  def dim(index) do
    raise ArgumentError, "dim/1 expects an index reference, got: #{inspect(index)}"
  end

  @spec bit_width(t()) :: pos_integer() | error()
  def bit_width(index) when is_reference(index) do
    Turbovec.Native.bit_width(index)
  end

  def bit_width(index) do
    raise ArgumentError, "bit_width/1 expects an index reference, got: #{inspect(index)}"
  end

  @spec calibration_state(t()) :: :uncalibrated | :calibrated | error()
  def calibration_state(index) when is_reference(index) do
    Turbovec.Native.calibration_state(index)
  end

  def calibration_state(index) do
    raise ArgumentError,
          "calibration_state/1 expects an index reference, got: #{inspect(index)}"
  end

  defp keyword!(opts, allowed, context) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "#{context} expects a keyword list, got: #{inspect(opts)}"
    end

    case Keyword.keys(opts) -- allowed do
      [] ->
        opts

      unknown ->
        raise ArgumentError,
              "unknown #{context} option(s) #{inspect(unknown)}; allowed: #{inspect(allowed)}"
    end
  end

  defp validate_open_dim(nil), do: :ok

  defp validate_open_dim(dim) when is_integer(dim) and dim >= 0 do
    cond do
      dim == 0 ->
        {:error, {:zero_dim}}

      rem(dim, 8) != 0 ->
        {:error, {:dim_not_multiple_of_8, dim}}

      dim > @max_dim ->
        {:error, {:dim_too_large, dim, @max_dim}}

      true ->
        :ok
    end
  end

  defp validate_open_dim(dim) do
    raise ArgumentError, "dim must be a non-negative integer or omitted, got: #{inspect(dim)}"
  end

  defp validate_bits(bits) when is_integer(bits) and bits >= 0 do
    if bits in [2, 3, 4] do
      :ok
    else
      {:error, {:bit_width_out_of_range, bits}}
    end
  end

  defp validate_bits(bits) do
    raise ArgumentError, "bits must be 2, 3, or 4, got: #{inspect(bits)}"
  end

  defp validate_id(id) when is_integer(id) and id >= 0 and id <= @max_u64, do: {:ok, id}

  defp validate_id(id) when is_integer(id) do
    {:error, {:id_out_of_range, id}}
  end

  defp validate_k(k) when is_integer(k) and k >= 0 and k <= @max_u64, do: {:ok, k}

  defp validate_k(k) when is_integer(k) and k > @max_u64 do
    {:error, {:k_out_of_range, k}}
  end

  defp validate_k(k) do
    raise ArgumentError, "k must be a non-negative integer, got: #{inspect(k)}"
  end

  defp encode_allowlist(nil), do: {:ok, nil}
  defp encode_allowlist(ids), do: encode_ids(ids)

  defp encode_ids(ids) when is_binary(ids) do
    size = byte_size(ids)

    if rem(size, 8) == 0 do
      {:ok, ids}
    else
      {:error, {:binary_length_not_multiple, size, 8}}
    end
  end

  defp encode_ids(ids) when is_list(ids) do
    encode_id_list(ids, <<>>)
  end

  defp encode_ids(ids) do
    raise ArgumentError,
          "ids must be a little-endian u64 binary or a list of non-negative integers, got: #{inspect(ids)}"
  end

  defp encode_id_list([], acc), do: {:ok, acc}

  defp encode_id_list([id | rest], acc)
       when is_integer(id) and id >= 0 and id <= @max_u64 do
    encode_id_list(rest, <<acc::binary, id::unsigned-64-little>>)
  end

  defp encode_id_list([id | _rest], _acc) when is_integer(id) do
    {:error, {:id_out_of_range, id}}
  end

  defp encode_id_list([id | _rest], _acc) do
    raise ArgumentError, "id must be a non-negative integer, got: #{inspect(id)}"
  end
end
