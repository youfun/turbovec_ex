defmodule TurbovecTest do
  use ExUnit.Case, async: true

  test "loads the rustler crate" do
    assert Turbovec.nif_loaded?()
    assert Turbovec.nif_info() == "0.1.0"
  end

  test "open rejects invalid bits and dim" do
    assert {:error, {:bit_width_out_of_range, 1}} = Turbovec.open(bits: 1)
    assert {:error, {:zero_dim}} = Turbovec.open(dim: 0)
    assert {:error, {:dim_not_multiple_of_8, 12}} = Turbovec.open(dim: 12)
    assert {:error, {:dim_too_large, 16_392, 16_384}} = Turbovec.open(dim: 16_392)
  end

  test "open with explicit dim and default bits" do
    assert {:ok, idx} = Turbovec.open(dim: 16)
    assert Turbovec.dim(idx) == 16
    assert Turbovec.bit_width(idx) == 4
    assert Turbovec.len(idx) == 0
  end

  test "lazy open does not commit dim until a non-empty add" do
    assert {:ok, idx} = Turbovec.open(bits: 4)
    assert Turbovec.dim(idx) == nil
    assert Turbovec.len(idx) == 0

    assert :ok = Turbovec.add(idx, <<>>, [])
    assert Turbovec.dim(idx) == nil

    vectors = pack_f32(List.duplicate(1.0, 16))
    assert :ok = Turbovec.add(idx, vectors, [7])
    assert Turbovec.dim(idx) == 16
    assert Turbovec.len(idx) == 1
  end

  test "add rejects malformed batches without mutating the index" do
    {:ok, idx} = Turbovec.open(dim: 16, bits: 4)
    good = pack_f32(List.duplicate(1.0, 16))

    assert {:error, {:ids_count_mismatch, 1, 2}} = Turbovec.add(idx, good, [1, 2])

    assert {:error, {:vector_buffer_not_multiple_of_dim, 1, 16}} =
             Turbovec.add(idx, <<0, 0, 0, 0>>, [1])

    nan = pack_f32([:nan | List.duplicate(0.0, 15)])
    assert {:error, {:invalid_value, 0, 0, :nan}} = Turbovec.add(idx, nan, [1])

    huge = pack_f32([1.0e20 | List.duplicate(0.0, 15)])
    assert {:error, {:invalid_value, 0, 0, _}} = Turbovec.add(idx, huge, [1])

    assert :ok = Turbovec.add(idx, good, [1])
    assert {:error, {:id_already_present, 1}} = Turbovec.add(idx, good, [1])

    assert {:error, {:duplicate_id_in_batch, 9}} =
             Turbovec.add(idx, pack_f32(List.duplicate(1.0, 32)), [9, 9])

    assert Turbovec.len(idx) == 1
  end

  test "search on a lazy uncommitted index returns empty shape without validating queries" do
    {:ok, idx} = Turbovec.open()
    assert {:ok, %{scores: <<>>, ids: <<>>, nq: 0, k: 0}} = Turbovec.search(idx, <<1, 2, 3, 4>>)

    assert {:ok, %{nq: 0, k: 0}} =
             Turbovec.search(idx, <<1, 2, 3, 4>>, allowlist: [99])

    assert {:ok, %{nq: 0, k: 0}} = Turbovec.search(idx, <<1>>)
    assert {:ok, %{nq: 0, k: 0}} = Turbovec.search(idx, <<1, 2, 3, 4>>, allowlist: <<1>>)
    assert {:error, :dim_uncommitted} = Turbovec.calibrate(idx, <<1>>)
  end

  test "search on a committed empty index validates queries and reports nq" do
    {:ok, idx} = Turbovec.open(dim: 16)
    query = pack_f32(List.duplicate(1.0, 16))

    assert {:ok, %{scores: <<>>, ids: <<>>, nq: 1, k: 0}} = Turbovec.search(idx, query, k: 10)

    assert {:error, {:query_buffer_not_multiple_of_dim, 1, 16}} =
             Turbovec.search(idx, <<0, 0, 0, 0>>)
  end

  test "normalized separated fixtures hit themselves at k=1" do
    dim = 16
    {:ok, idx} = Turbovec.open(dim: dim, bits: 4)

    a = l2_normalize(List.duplicate(1.0, 8) ++ List.duplicate(0.0, 8))
    b = l2_normalize(List.duplicate(0.0, 8) ++ List.duplicate(1.0, 8))

    assert :ok = Turbovec.add(idx, pack_f32(a ++ b), [1001, 1002])
    assert Turbovec.len(idx) == 2

    assert {:ok, %{ids: ids_a, nq: 1, k: 1}} = Turbovec.search(idx, pack_f32(a), k: 1)
    assert unpack_ids(ids_a) == [1001]

    assert {:ok, %{ids: ids_b, nq: 1, k: 1}} = Turbovec.search(idx, pack_f32(b), k: 1)
    assert unpack_ids(ids_b) == [1002]

    assert {:ok, %{ids: both, nq: 2, k: 1}} = Turbovec.search(idx, pack_f32(a ++ b), k: 1)
    assert unpack_ids(both) == [1001, 1002]
  end

  test "search returns effective k and packed scores" do
    {:ok, idx} = Turbovec.open(dim: 16, bits: 4)
    a = l2_normalize(List.duplicate(1.0, 16))
    b = l2_normalize([-1.0 | List.duplicate(0.0, 15)])
    assert :ok = Turbovec.add(idx, pack_f32(a ++ b), [1, 2])

    assert {:ok, %{k: 2, nq: 1, scores: scores, ids: ids}} =
             Turbovec.search(idx, pack_f32(a), k: 10)

    assert byte_size(scores) == 8
    assert unpack_ids(ids) == [1, 2]
    [first, second] = unpack_f32(scores)
    assert first > second

    assert {:ok, %{k: 0, nq: 1, scores: <<>>, ids: <<>>}} =
             Turbovec.search(idx, pack_f32(a), k: 0)
  end

  test "search allowlist filters and rejects unknown or empty lists" do
    {:ok, idx} = Turbovec.open(dim: 16, bits: 4)
    a = l2_normalize(List.duplicate(1.0, 16))
    b = l2_normalize([-1.0 | List.duplicate(0.0, 15)])
    assert :ok = Turbovec.add(idx, pack_f32(a ++ b), [1, 2])

    assert {:ok, %{k: 1, ids: ids}} =
             Turbovec.search(idx, pack_f32(a), k: 10, allowlist: [2, 2])

    assert unpack_ids(ids) == [2]
    assert {:error, {:allowlist_empty}} = Turbovec.search(idx, pack_f32(a), allowlist: [])
    assert {:error, {:unknown_id, 99}} = Turbovec.search(idx, pack_f32(a), allowlist: [99])
  end

  test "contains? and remove follow live ids and survive swap_remove" do
    {:ok, idx} = Turbovec.open(dim: 16, bits: 4)
    a = l2_normalize(List.duplicate(1.0, 16))
    b = l2_normalize([-1.0 | List.duplicate(0.0, 15)])
    c = l2_normalize([0.0, 1.0 | List.duplicate(0.0, 14)])
    assert :ok = Turbovec.add(idx, pack_f32(a ++ b ++ c), [1, 2, 3])

    assert Turbovec.contains?(idx, 1)
    assert Turbovec.contains?(idx, 2)
    refute Turbovec.contains?(idx, 99)
    assert Turbovec.remove(idx, 99) == false
    assert Turbovec.len(idx) == 3

    assert Turbovec.remove(idx, 1) == true
    refute Turbovec.contains?(idx, 1)
    assert Turbovec.contains?(idx, 2)
    assert Turbovec.contains?(idx, 3)
    assert Turbovec.len(idx) == 2
    assert Turbovec.remove(idx, 1) == false

    assert {:ok, %{ids: ids}} = Turbovec.search(idx, pack_f32(b), k: 2)
    assert unpack_ids(ids) == [2, 3]

    assert {:error, {:unknown_id, 1}} = Turbovec.search(idx, pack_f32(b), allowlist: [1])
    assert {:ok, %{ids: allowed}} = Turbovec.search(idx, pack_f32(b), k: 2, allowlist: [2, 3])
    assert unpack_ids(allowed) == [2, 3]

    huge = 0x1_0000_0000_0000_0000
    assert {:error, {:id_out_of_range, ^huge}} = Turbovec.remove(idx, huge)
    assert {:error, {:id_out_of_range, ^huge}} = Turbovec.contains?(idx, huge)
  end

  test "write/load snapshot round-trips ids and leaves the original unbound" do
    dir = tmp_dir()
    path = Path.join(dir, "index.tvim")
    {:ok, idx} = Turbovec.open(dim: 16, bits: 4)
    a = l2_normalize(List.duplicate(1.0, 16))
    b = l2_normalize([-1.0 | List.duplicate(0.0, 15)])
    assert :ok = Turbovec.add(idx, pack_f32(a ++ b), [11, 22])
    assert :ok = Turbovec.write(idx, path)
    assert true = Turbovec.remove(idx, 11)

    assert {:ok, loaded} = Turbovec.load(path)
    assert Turbovec.len(loaded) == 2
    assert Turbovec.dim(loaded) == 16
    assert Turbovec.contains?(loaded, 11)
    assert Turbovec.contains?(loaded, 22)
    refute Turbovec.contains?(idx, 11)

    assert {:ok, %{ids: ids}} = Turbovec.search(loaded, pack_f32(a), k: 1)
    assert unpack_ids(ids) == [11]
  end

  test "to_bytes/from_bytes match a write snapshot and reject a sync container" do
    dir = tmp_dir()
    snap = Path.join(dir, "snap.tvim")
    container = Path.join(dir, "sync.tvim")
    {:ok, idx} = Turbovec.open(dim: 16, bits: 4)
    vec = l2_normalize(List.duplicate(1.0, 16))
    assert :ok = Turbovec.add(idx, pack_f32(vec), [7])
    assert :ok = Turbovec.write(idx, snap)
    assert {:ok, bytes} = Turbovec.to_bytes(idx)
    assert bytes == File.read!(snap)

    assert {:ok, restored} = Turbovec.from_bytes(bytes)
    assert Turbovec.contains?(restored, 7)

    assert :ok = Turbovec.sync(idx, container)
    container_bytes = File.read!(container)
    refute container_bytes == bytes
    assert {:error, {:io, :invalid_data, reason}} = Turbovec.from_bytes(container_bytes)
    assert reason =~ "sync container"

    assert :ok = Turbovec.add(idx, pack_f32(l2_normalize(List.duplicate(0.5, 16))), [8])
    assert :ok = Turbovec.sync(idx, container)
    incremental = File.read!(container)
    assert {:error, {:io, :invalid_data, _}} = Turbovec.from_bytes(incremental)

    assert {:ok, loaded} = Turbovec.load(container)
    assert Turbovec.contains?(loaded, 7)
    assert Turbovec.contains?(loaded, 8)
  end

  test "lazy uncommitted indexes can write but cannot sync" do
    dir = tmp_dir()
    {:ok, idx} = Turbovec.open()
    assert :ok = Turbovec.write(idx, Path.join(dir, "lazy.tvim"))
    assert {:ok, loaded} = Turbovec.load(Path.join(dir, "lazy.tvim"))
    assert Turbovec.dim(loaded) == nil

    assert {:error, {:io, :invalid_input, reason}} =
             Turbovec.sync(idx, Path.join(dir, "lazy.sync"))

    assert reason =~ "lazy"
  end

  test "sync binds a path and detects a foreign writer" do
    dir = tmp_dir()
    path = Path.join(dir, "shared.tvim")
    {:ok, a} = populated_index()

    assert :ok = Turbovec.sync(a, path)
    assert {:ok, b} = Turbovec.load(path)
    assert :ok = Turbovec.add(a, pack_f32(l2_normalize(List.duplicate(0.5, 16))), [99])
    assert :ok = Turbovec.sync(a, path)

    assert {:error, {:io, :invalid_data, reason}} = Turbovec.sync(b, path)
    assert reason =~ "another writer" or reason =~ "no longer matches"

    assert {:ok, loaded} = Turbovec.load(path)
    assert Turbovec.contains?(loaded, 99)
    refute Turbovec.contains?(b, 99)
  end

  test "switching sync path full-writes the new file" do
    dir = tmp_dir()
    first = Path.join(dir, "first.tvim")
    second = Path.join(dir, "second.tvim")
    {:ok, idx} = populated_index()
    assert :ok = Turbovec.sync(idx, first)
    before = File.read!(first)
    assert :ok = Turbovec.add(idx, pack_f32(l2_normalize(List.duplicate(0.25, 16))), [2])
    assert :ok = Turbovec.sync(idx, second)
    assert File.read!(first) == before
    assert {:ok, loaded} = Turbovec.load(second)
    assert Turbovec.contains?(loaded, 1)
    assert Turbovec.contains?(loaded, 2)
  end

  test "calibrate requires a committed dim and distinguishes calibrated state" do
    {:ok, lazy} = Turbovec.open()
    sample = varied_sample(16, 4)
    assert {:error, :dim_uncommitted} = Turbovec.calibrate(lazy, sample)
    assert :ok = Turbovec.prepare(lazy)

    {:ok, idx} = Turbovec.open(dim: 16, bits: 4)
    assert Turbovec.calibration_state(idx) == :uncalibrated

    assert {:error, {:sample_too_small, 1, 2}} =
             Turbovec.calibrate(idx, pack_f32(l2_normalize(List.duplicate(1.0, 16))))

    assert :ok = Turbovec.calibrate(idx, sample)
    assert Turbovec.calibration_state(idx) == :calibrated
    assert :ok = Turbovec.add(idx, pack_f32(l2_normalize(List.duplicate(1.0, 16))), [1])
    assert :ok = Turbovec.prepare(idx)

    assert {:ok, %{ids: ids}} =
             Turbovec.search(idx, pack_f32(l2_normalize(List.duplicate(1.0, 16))), k: 1)

    assert unpack_ids(ids) == [1]
  end

  test "store owns the index and does not serialize search through the mailbox" do
    dir = tmp_dir()
    path = Path.join(dir, "owned.tvim")
    {:ok, pid} = Turbovec.Store.start_link(path: path, dim: 16, bits: 4)
    vec = l2_normalize(List.duplicate(1.0, 16))
    assert :ok = Turbovec.Store.add(pid, pack_f32(vec), [5])
    assert Turbovec.Store.contains?(pid, 5)
    assert {:ok, %{ids: ids}} = Turbovec.Store.search(pid, pack_f32(vec), k: 1)
    assert unpack_ids(ids) == [5]
    assert :ok = Turbovec.Store.sync(pid)
    assert Process.alive?(pid)

    :ok = GenServer.stop(pid)
    {:ok, reloaded} = Turbovec.Store.start_link(path: path)
    assert Turbovec.Store.contains?(reloaded, 5)
    assert Turbovec.Store.dim(reloaded) == 16
  end

  test "store without a path cannot sync" do
    {:ok, pid} = Turbovec.Store.start_link(dim: 16)
    assert {:error, :no_path} = Turbovec.Store.sync(pid)
  end

  test "store rejects unknown options and non-keyword input at the API boundary" do
    assert_raise ArgumentError, fn -> Turbovec.Store.start_link(bogus: true) end
    assert_raise ArgumentError, fn -> Turbovec.Store.start_link(:not_a_list) end
    assert_raise ArgumentError, fn -> Turbovec.Store.start_link(dim: :nope) end
  end

  test "Nx adapter packs little-endian tensors when Nx is available" do
    if Code.ensure_loaded?(Nx) do
      raw = Nx.tensor([List.duplicate(1.0, 16)], type: :f32)
      tensor = Turbovec.Nx.l2_normalize(raw)
      binary = Turbovec.Nx.to_f32_binary(tensor)
      assert byte_size(binary) == 64

      {:ok, idx} = Turbovec.open(dim: 16, bits: 4)
      ids = Nx.tensor([42], type: :u64)
      assert :ok = Turbovec.add(idx, binary, Turbovec.Nx.to_u64_binary(ids))
      assert {:ok, %{ids: result}} = Turbovec.search(idx, binary, k: 1)
      assert unpack_ids(result) == [42]
    else
      assert_raise RuntimeError, ~r/optional :nx/, fn ->
        Turbovec.Nx.to_f32_binary(:nope)
      end
    end
  end

  test "type errors raise ArgumentError" do
    {:ok, idx} = Turbovec.open(dim: 16)

    assert_raise ArgumentError, fn -> Turbovec.open(dim: :nope) end
    assert_raise ArgumentError, fn -> Turbovec.search(idx, pack_f32([1.0]), k: -1) end
    assert_raise ArgumentError, fn -> Turbovec.add(idx, <<>>, [:bad]) end
    assert_raise ArgumentError, fn -> Turbovec.remove(idx, :bad) end
    assert_raise ArgumentError, fn -> Turbovec.contains?(:not_an_index, 1) end
    assert_raise ArgumentError, fn -> Turbovec.write(idx, :not_a_path) end
    assert_raise ArgumentError, fn -> Turbovec.len(:not_an_index) end
  end

  defp populated_index do
    {:ok, idx} = Turbovec.open(dim: 16, bits: 4)
    vec = l2_normalize(List.duplicate(1.0, 16))
    :ok = Turbovec.add(idx, pack_f32(vec), [1])
    {:ok, idx}
  end

  defp varied_sample(dim, rows) do
    values =
      for row <- 0..(rows - 1), coord <- 0..(dim - 1) do
        :math.sin((row + 1) * (coord + 1) / 3)
      end

    pack_f32(values)
  end

  defp tmp_dir do
    path = Path.join(System.tmp_dir!(), "turbovec-#{System.unique_integer([:positive])}")
    File.mkdir_p!(path)
    path
  end

  defp pack_f32(values) do
    for value <- values, into: <<>>, do: pack_one_f32(value)
  end

  defp pack_one_f32(:nan), do: <<0x7FC0_0000::unsigned-32-little>>
  defp pack_one_f32(value) when is_number(value), do: <<value::float-32-little>>

  defp unpack_f32(<<>>), do: []
  defp unpack_f32(<<value::float-32-little, rest::binary>>), do: [value | unpack_f32(rest)]

  defp unpack_ids(<<>>), do: []

  defp unpack_ids(<<id::unsigned-64-little, rest::binary>>), do: [id | unpack_ids(rest)]

  defp l2_normalize(vec) do
    norm = :math.sqrt(Enum.reduce(vec, 0.0, fn x, acc -> acc + x * x end))
    Enum.map(vec, &(&1 / norm))
  end
end
