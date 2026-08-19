defmodule Turbovec.Store do
  @moduledoc """
  OTP owner for a `Turbovec.Index` resource.

  The process holds the NIF reference so a caller crash does not drop a
  multi-gigabyte index. Search is not serialised through the mailbox;
  the GenServer only owns the handle.

  `terminate/2` may `sync` when started with `sync_on_terminate: true`,
  but that does not cover `:kill`, a VM crash, or a shutdown timeout.
  Reliable persistence still needs an explicit or periodic `sync/1`.

  One writer per path is a caller precondition. This module does not
  register or lock paths.
  """

  use GenServer

  @type t :: GenServer.server()
  @allowed_opts [:name, :path, :dim, :bits, :sync_on_terminate]

  @doc """
  Start an owner process.

  Options:

    * `:name` — optional process name
    * `:path` — optional `.tvim` path. Loaded if the file exists;
      otherwise a new index is opened and later `sync/1` writes here.
    * `:dim` / `:bits` — forwarded to `Turbovec.open/1` when creating
    * `:sync_on_terminate` — default `false`
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ [])

  def start_link(opts) when is_list(opts) do
    config = normalize_opts!(opts)
    gen_opts = if config.name, do: [name: config.name], else: []
    GenServer.start_link(__MODULE__, config, gen_opts)
  end

  def start_link(opts) do
    raise ArgumentError,
          "Turbovec.Store.start_link/1 expects a keyword list, got: #{inspect(opts)}"
  end

  @spec index(t()) :: Turbovec.Index.t()
  def index(server) do
    GenServer.call(server, :index)
  end

  @spec add(t(), Turbovec.Index.f32_matrix(), Turbovec.Index.u64_ids()) :: :ok | {:error, term()}
  def add(server, vectors, ids) do
    Turbovec.add(index(server), vectors, ids)
  end

  @spec search(t(), Turbovec.Index.f32_matrix(), keyword()) :: {:ok, map()} | {:error, term()}
  def search(server, queries, opts \\ []) do
    Turbovec.search(index(server), queries, opts)
  end

  @spec remove(t(), non_neg_integer()) :: boolean() | {:error, term()}
  def remove(server, id) do
    Turbovec.remove(index(server), id)
  end

  @spec contains?(t(), non_neg_integer()) :: boolean() | {:error, term()}
  def contains?(server, id) do
    Turbovec.contains?(index(server), id)
  end

  @spec calibrate(t(), Turbovec.Index.f32_matrix()) :: :ok | {:error, term()}
  def calibrate(server, sample) do
    Turbovec.calibrate(index(server), sample)
  end

  @spec prepare(t()) :: :ok | {:error, term()}
  def prepare(server) do
    Turbovec.prepare(index(server))
  end

  @spec write(t(), Path.t(), keyword()) :: :ok | {:error, term()}
  def write(server, path, opts \\ []) do
    Turbovec.write(index(server), path, opts)
  end

  @spec sync(t()) :: :ok | {:error, term()}
  def sync(server) do
    case GenServer.call(server, :sync_target) do
      {:ok, path} -> Turbovec.sync(index(server), path)
      {:error, _} = error -> error
    end
  end

  @spec len(t()) :: non_neg_integer() | {:error, term()}
  def len(server), do: Turbovec.len(index(server))

  @spec dim(t()) :: non_neg_integer() | nil | {:error, term()}
  def dim(server), do: Turbovec.dim(index(server))

  @spec bit_width(t()) :: pos_integer() | {:error, term()}
  def bit_width(server), do: Turbovec.bit_width(index(server))

  @spec calibration_state(t()) :: :uncalibrated | :calibrated | {:error, term()}
  def calibration_state(server), do: Turbovec.calibration_state(index(server))

  @impl true
  def init(config) do
    with {:ok, index} <- open_or_load(config) do
      {:ok,
       %{
         index: index,
         path: config.path,
         sync_on_terminate: config.sync_on_terminate
       }}
    end
  end

  @impl true
  def handle_call(:index, _from, state), do: {:reply, state.index, state}

  def handle_call(:sync_target, _from, %{path: nil} = state) do
    {:reply, {:error, :no_path}, state}
  end

  def handle_call(:sync_target, _from, state) do
    {:reply, {:ok, state.path}, state}
  end

  @impl true
  def terminate(_reason, %{sync_on_terminate: true, path: path, index: index})
      when is_binary(path) do
    _ = Turbovec.sync(index, path)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  defp normalize_opts!(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError,
            "Turbovec.Store.start_link/1 expects a keyword list, got: #{inspect(opts)}"
    end

    case Keyword.keys(opts) -- @allowed_opts do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "unknown Turbovec.Store.start_link/1 option(s) #{inspect(unknown)}; allowed: #{inspect(@allowed_opts)}"
    end

    name = Keyword.get(opts, :name)
    path = Keyword.get(opts, :path)
    dim = Keyword.get(opts, :dim)
    bits = Keyword.get(opts, :bits)
    sync_on_terminate = Keyword.get(opts, :sync_on_terminate, false)

    unless is_nil(name) or is_atom(name) or is_tuple(name) do
      raise ArgumentError, "name must be a valid GenServer name or omitted, got: #{inspect(name)}"
    end

    unless is_nil(path) or is_binary(path) do
      raise ArgumentError, "path must be a binary or omitted, got: #{inspect(path)}"
    end

    unless is_boolean(sync_on_terminate) do
      raise ArgumentError,
            "sync_on_terminate must be a boolean, got: #{inspect(sync_on_terminate)}"
    end

    unless is_nil(dim) or (is_integer(dim) and dim >= 0) do
      raise ArgumentError, "dim must be a non-negative integer or omitted, got: #{inspect(dim)}"
    end

    unless is_nil(bits) or is_integer(bits) do
      raise ArgumentError, "bits must be 2, 3, or 4, got: #{inspect(bits)}"
    end

    %{name: name, path: path, dim: dim, bits: bits, sync_on_terminate: sync_on_terminate}
  end

  defp open_or_load(%{path: path} = config) when is_binary(path) do
    if File.exists?(path) do
      Turbovec.load(path)
    else
      Turbovec.open(open_opts(config))
    end
  end

  defp open_or_load(config), do: Turbovec.open(open_opts(config))

  defp open_opts(config) do
    []
    |> maybe_put(:dim, config.dim)
    |> maybe_put(:bits, config.bits)
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)
end
