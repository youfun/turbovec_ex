# turbovec

Elixir NIF bindings for [turbovec](https://github.com/RyanCodrai/turbovec) — a local TurboQuant vector index on the BEAM.

Wraps the official Rust `IdMapIndex`: stable `u64` ids, add / search / remove, optional TQ+ calibration, and v7 snapshot/`sync` persistence. Scores are **inner product**. This is an in-process O(n) SIMD scan, not HNSW and not a hosted vector database.

Repository: [github.com/youfun/turbovec_ex](https://github.com/youfun/turbovec_ex)

## Install

Hex is not published yet. Depend on this repository over git:

```elixir
def deps do
  [
    {:turbovec, git: "https://github.com/youfun/turbovec_ex.git"}
  ]
end
```

Then:

```bash
mix deps.get
mix compile
```

The NIF compiles from source. You need a **64-bit** host with:

- Elixir 1.17+ / OTP 26+
- [Rust](https://rustup.rs/) 1.89+

Pin a revision if you want a locked install:

```elixir
{:turbovec, git: "https://github.com/youfun/turbovec_ex.git", ref: "main"}
```

Optional Nx helpers (`Turbovec.Nx`) need `:nx` in the host app:

```elixir
{:nx, "~> 0.9"}
```

## Usage

Vectors, queries, and scores are packed little-endian `f32` binaries of length `n * dim * 4`. Ids are packed little-endian `u64`, or a small integer list on write.

```elixir
{:ok, idx} = Turbovec.open(dim: 1536, bits: 4)
:ok = Turbovec.add(idx, vectors_f32le, [1001, 1002])

{:ok, %{scores: scores, ids: ids, nq: nq, k: k}} =
  Turbovec.search(idx, query_f32le, k: 10)

true = Turbovec.contains?(idx, 1001)
true = Turbovec.remove(idx, 1002)

:ok = Turbovec.write(idx, "index.tvim")
{:ok, idx} = Turbovec.load("index.tvim")
```

Keep a large index in an OTP owner so a caller crash does not drop it. Search runs in the caller process, not through the mailbox:

```elixir
{:ok, pid} = Turbovec.Store.start_link(path: "index.tvim", dim: 1536, bits: 4)
{:ok, %{ids: ids}} = Turbovec.Store.search(pid, query_f32le, k: 10)
```

Recommended TQ+ calibration needs an explicit `dim` **before** ingest. A lazy index (`open/1` without `:dim`) returns `{:error, :dim_uncommitted}` from `calibrate/2`.

```elixir
{:ok, idx} = Turbovec.open(dim: 1536, bits: 4)
:ok = Turbovec.calibrate(idx, sample_f32le)
:ok = Turbovec.add(idx, vectors_f32le, ids)
```

`sync/2` incrementally persists a claimed v7 container and binds that path. One writer per path is a caller precondition; the nonce is not a lock.

For cosine, L2-normalize first. `Turbovec.Nx.l2_normalize/1` can do that when Nx is available.

## Develop

```bash
mix deps.get
mix test
```

Design notes and the public contract are in [PLAN.md](PLAN.md).

## License

MIT. The wrapped Rust crate is also MIT.
