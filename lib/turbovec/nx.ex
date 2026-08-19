if Code.ensure_loaded?(Nx) do
  defmodule Turbovec.Nx do
    @moduledoc """
    Optional adapter from Nx tensors to packed little-endian binaries.

    This module is compiled only when `:nx` is available. Vectors and
    queries should be `{n, dim}` or `{dim}` `:f32` tensors; ids should
    be `{n}` `:u64` tensors.
    """

    @compile {:no_warn_undefined, Nx}

    @spec to_f32_binary(Nx.Tensor.t()) :: binary()
    def to_f32_binary(%Nx.Tensor{} = tensor) do
      require_type!(tensor, {:f, 32})
      native_f32_to_little(Nx.to_binary(tensor))
    end

    def to_f32_binary(other) do
      raise ArgumentError, "expected an Nx tensor, got: #{inspect(other)}"
    end

    @spec to_u64_binary(Nx.Tensor.t()) :: binary()
    def to_u64_binary(%Nx.Tensor{} = tensor) do
      require_type!(tensor, {:u, 64})
      native_u64_to_little(Nx.to_binary(tensor))
    end

    def to_u64_binary(other) do
      raise ArgumentError, "expected an Nx tensor, got: #{inspect(other)}"
    end

    @spec l2_normalize(Nx.Tensor.t()) :: Nx.Tensor.t()
    def l2_normalize(%Nx.Tensor{} = tensor) do
      require_type!(tensor, {:f, 32})
      axes = normalize_axes(tensor)
      norms = Nx.LinAlg.norm(tensor, axes: axes, keep_axes: true)
      Nx.divide(tensor, Nx.max(norms, 1.0e-12))
    end

    defp require_type!(tensor, expected) do
      case Nx.type(tensor) do
        ^expected ->
          :ok

        actual ->
          raise ArgumentError,
                "expected Nx tensor type #{inspect(expected)}, got #{inspect(actual)}"
      end
    end

    defp normalize_axes(tensor) do
      case Nx.rank(tensor) do
        1 ->
          [0]

        2 ->
          [1]

        rank ->
          raise ArgumentError, "expected rank 1 or 2 tensor, got rank #{rank}"
      end
    end

    if System.endianness() == :little do
      defp native_f32_to_little(binary), do: binary
      defp native_u64_to_little(binary), do: binary
    else
      defp native_f32_to_little(binary) do
        for <<value::float-native-32 <- binary>>, into: <<>> do
          <<value::float-little-32>>
        end
      end

      defp native_u64_to_little(binary) do
        for <<value::unsigned-native-64 <- binary>>, into: <<>> do
          <<value::unsigned-little-64>>
        end
      end
    end
  end
else
  defmodule Turbovec.Nx do
    @moduledoc """
    Optional adapter from Nx tensors to packed little-endian binaries.

    Add `{:nx, "~> 0.9", optional: true}` to the host application to
    enable this module.
    """

    @spec to_f32_binary(term()) :: no_return()
    def to_f32_binary(_tensor), do: missing_nx!()

    @spec to_u64_binary(term()) :: no_return()
    def to_u64_binary(_tensor), do: missing_nx!()

    @spec l2_normalize(term()) :: no_return()
    def l2_normalize(_tensor), do: missing_nx!()

    defp missing_nx! do
      raise RuntimeError, "Turbovec.Nx requires the optional :nx dependency"
    end
  end
end
