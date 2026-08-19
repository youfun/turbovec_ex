# turbovec_ex — Elixir NIF 适配计划

评审对象：本文件 + 当前仓库骨架。算法与 NIF 热路径尚未实现。

上游：[RyanCodrai/turbovec](https://github.com/RyanCodrai/turbovec) 1.0.0（crates.io），论文 [TurboQuant](https://arxiv.org/abs/2504.19874)。

---

## 1. 一句话

用 **Rustler** 薄包 crates.io 上的 `turbovec 1.0`，默认只暴露 **`IdMapIndex`**。索引活在 NIF resource + `RwLock` 里；重操作用 dirty NIF。不重写量化，不走 Port，第一期不做服务端向量库。

---

## 2. 已采用的默认（可改）

上一轮未决问题已在第 13 节完成评审，骨架按确认后的默认继续推进。

| 项 | 默认 | 理由 |
|---|---|---|
| 仓库目录名 | `turbovec_ex` | 与 GitHub repo 同名；不把个人机器绝对路径写进产品合同 |
| OTP app / hex 名 | `:turbovec` | 调用方写 `Turbovec.search/3` |
| 第一期索引类型 | 只包 `IdMapIndex` | Elixir 需要稳定 `u64` id；`swap_remove` 的 slot 语义不适合默认 API |
| OTP 拥有者 | 先留 `Turbovec.Store` 模块位，实现放里程碑 5 | 热路径测试以 `Index` 为准 |
| Nx | 里程碑 6，`:nx` optional | 第一期只收 packed `f32` / `u64` binary |
| rayon 线程 | 只尊重 BEAM 启动前设置的 `RAYON_NUM_THREADS`；库不设默认 | BEAM dirty scheduler 与 rayon 会抢核，但 rayon pool 是进程全局资源；需要实测后给部署建议 |

未采纳、明确不做：

- vendor turbovec 源码
- 包 `TurboQuantIndex`（slot 索引）作为公开 API
- 在 NIF 里做 embedding
- 第一期 Phoenix / Ecto / 多节点
- 包 `turbovec::convert`（v5/v6 → v7 让用户用上游 CLI）

---

## 3. 目标与非目标

### 目标

- 在 BEAM 上对本机量化索引做 add / search / remove / calibrate / 落盘
- 行为与上游 Python `IdMapIndex` 对齐（分数是内积、校准显式、v7 格式）
- 百万～千万级、中高维 embedding 的**本地**检索（O(n) SIMD 扫描）
- 调用方可把 resource 传给多个 process 并发 search

### 非目标

- 对数复杂度 ANN（HNSW / IVF）
- GPU、分布式、多租户服务
- 精确 L2 / 保存原向量
- 替代 Qdrant / pgvector

---

## 4. 架构

```
Elixir  Turbovec / Turbovec.Index / Turbovec.Store
            │
            ▼
        Turbovec.Native          (Rustler，otp_app: :turbovec)
            │
            ▼
   native/turbovec_nif           (cdylib)
            │  ResourceArc<IndexResource>
            │  IndexResource { RwLock<IdMapIndex> }
            ▼
   crates.io turbovec 1.0        (编码 / SIMD / v7)
```

### 所有权

- NIF resource 是 Rustler 的 `ResourceArc<IndexResource>`，`IndexResource` 直接持有 `RwLock<turbovec::IdMapIndex>`；`ResourceArc` 已经是 Arc-like，不再套一层 `Arc`
- Elixir 侧看到的是 `reference()`；最后一个 ref 消失时 destructor `drop` 整个索引
- 业务代码应通过 `Turbovec.Store`（里程碑 5）持有 ref，避免 process 挂掉把数 GB 索引丢掉
- `search` 拿读锁，可重叠；`add` / `remove` / `calibrate` / `sync` 拿写锁
- binary 解码、基础长度校验应尽量在拿锁前完成；`search` 得到上游拥有的结果 `Vec` 后立即释放读锁，再构造 BEAM binary
- 不得对 poisoned `RwLock` 调用 `.unwrap()`；锁中发生意外 panic 后把 resource 视为不可继续使用并返回明确错误

### 调度器

| 操作 | NIF 类型 | 原因 |
|---|---|---|
| `search` / `add` / `remove` / `contains?` / `calibrate` / `prepare` | DirtyCpu | 可达毫秒～秒；load 后首次 id lookup 会 O(n) 建表 |
| `write` / `load` / `sync` | DirtyIo | 文件 + fsync |
| `to_bytes` / `from_bytes` | DirtyCpu | 线性扫描、分配并复制大索引，不是短操作 |
| `len` / `dim` / `bit_width` / `calibration_state` | 普通 NIF | 保证 O(1)；实现后用基准确认 |

禁止在普通 NIF 里做扫描或编码。

Dirty NIF 不可取消：调用 process timeout、退出或丢弃结果后，已经开始的 Rust 工作仍会跑完。对 mutating NIF，调用方必须把超时后的结果视为未知（可能尚未开始，也可能已经完整提交），并通过 idempotent 业务协议处理重试。

### 数据拷贝

Elixir binary **不保证 4 字节对齐**，禁止 `transmute` 成 `&[f32]`。

热路径：

1. 先校验 byte size 是元素宽度的整数倍，并对 `n * dim * 4`、`nq * k` 等做 checked arithmetic
2. 用 `f32::from_le_bytes` / `u64::from_le_bytes` 显式解 little-endian，拷进对齐的 `Vec`；不依赖 host endian
3. 结果用 packed binary 回传：scores = `<<f32_le * (nq * effective_k)>>`，ids = `<<u64_le * (nq * effective_k)>>`
4. 不要把大矩阵编成 `list(float)`

相对全库扫描，这次拷贝可忽略。对齐错误会变成 silent UB。

### rayon

turbovec 内部用全局 rayon。OTP dirty CPU scheduler 数量与 `num_cpus` 接近时会过订阅。

第一期：

- 只尊重在启动 BEAM **之前**配置的 `RAYON_NUM_THREADS`
- 不在 NIF load 中修改进程环境，也不调用 `build_global()` 抢占全局 rayon pool；其他 Rust NIF 可能先初始化同一个 pool
- 不实现 Python 那套 fork-safe pool（BEAM 不这么 fork）
- 不在库内设置默认值；里程碑 1 在 OTP 26～28 上比较 rayon 1 / 默认、单调用 / 多并发调用，再给部署建议

---

## 5. 仓库布局

```
turbovec_ex/                     # 目录名
  PLAN.md                        # 本文件
  README.md
  mix.exs                        # app: :turbovec
  Cargo.toml                     # rust workspace
  lib/
    turbovec.ex                  # 门面，委托 Index
    turbovec/native.ex           # Rustler 加载
    turbovec/index.ex            # 公开索引 API（骨架）
    turbovec/store.ex            # OTP 拥有者（骨架）
  native/turbovec_nif/
    Cargo.toml                   # rustler；实现期加 turbovec = "1.0"
    src/lib.rs                   # 当前只有冒烟 NIF
  test/
```

GitHub：[`youfun/turbovec_ex`](https://github.com/youfun/turbovec_ex)（与目录同名）。`youfun/turbovec` 已是上游 fork，不能占用。

Hex 包名计划为 `:turbovec`。若 hex.pm 已被占，再改为 `:turbovec_ex`。

---

## 6. 计划中的 Elixir API

与上游 Python 对齐，错误用 tagged tuple。

```elixir
{:ok, idx} = Turbovec.open(dim: 1536, bits: 4)
:ok = Turbovec.calibrate(idx, sample_f32)
:ok = Turbovec.add(idx, vectors_f32, ids)
{:ok, %{scores: scores, ids: ids, nq: nq, k: k}} =
  Turbovec.search(idx, query_f32, k: 10, allowlist: [1001, 1002])
true = Turbovec.remove(idx, 1002)
true = Turbovec.contains?(idx, 1001)
:ok = Turbovec.sync(idx, "index.tvim")
{:ok, idx} = Turbovec.load("index.tvim")
```

### 构造

| 函数 | 语义 |
|---|---|
| `open/1` | `dim:` 可省略（lazy，第一次非空 `add` 锁定）；`bits:` 默认 `4`，必须 ∈ `{2,3,4}` |
| `load/1` | 读 v7 `.tvim`；格式、版本和结构错误按 `io::ErrorKind` 映射，除非 wrapper 显式做受测的 header 探测，否则不承诺 typed version tuple |

`dim` 必须是正的 8 倍数且 `<= 16384`，即实际合法范围为 `8..=16384` 的 8 倍数。

packed binary 不携带二维 shape。lazy index 的第一次非空 `add/3` 用 ids 数量推导行数和 dim，并调用上游 `add_with_ids_2d`；空 batch 不提交 dim。`calibrate/2` 没有 ids 可供推导，因此只接受已经提交 dim 的 index。要在 ingest 前做推荐的 TQ+ 校准，调用方必须 `open(dim: ...)`；lazy index 上调用 `calibrate/2` 返回 `{:error, :dim_uncommitted}`，不得猜测 shape。

### 写入

| 函数 | 语义 |
|---|---|
| `add/3` | `vectors` 为 `n * dim` 个 f32le；`ids` 为 `n` 个 u64（binary 或小整数列表）；调用 checked `add_with_ids_2d` |
| `remove/2` | O(1)；不存在返回 `false` |
| `calibrate/2` | 显式 TQ+；样本责任在调用方 |
| `prepare/1` | 预热 rotation / codebook / blocked layout |

### 查询

| 函数 | 语义 |
|---|---|
| `search/3` | 分数是 **inner product**。`k:` 默认 10。`allowlist:` 可选 u64 列表/binary；调用 checked `try_search_with_allowlist` |
| `contains?/2` | id 是否存在 |
| `len/1` `dim/1` `bit_width/1` `calibration_state/1` | 只读 |

cosine：调用方先 L2 normalize（里程碑 6 的 `Turbovec.Nx` 可代劳）。NIF 不改分数定义。

返回 map 中的 `k` 是上游给出的 **effective k**，不是请求值：无 allowlist 时为 `min(requested_k, len)`；有 allowlist 时为 `min(requested_k, distinct live allowed ids)`。结果不填充 sentinel。空 allowlist 是错误，unknown id 使整次查询失败，重复 allowlist id 合法并去重。

lazy 且未提交 dim 的 index 按上游合同直接返回 `%{nq: 0, k: 0}` 的空结果，不校验 query/allowlist；已提交 dim 但为空的 index 会校验 query，并返回实际 `nq`、`k: 0`。这个区别必须有测试。

### 落盘

| 函数 | 语义 |
|---|---|
| `write/2` | 完整快照，默认 durable；不把内存 index 绑定到 path |
| `sync/2` | v7 增量并绑定 path；未提交 dim 的 lazy index 不支持 sync；同一 path 单 writer 是调用方前置条件 |
| `to_bytes/1` `from_bytes/1` | 内存快照（`write` 格式，不是 sync 容器） |

`sync` 的 nonce 检查可发现部分 foreign/stale writer 情况，但不是互斥锁，也不保证两个首次争用同一路径的 writer 必有一个失败。第一期不做进程内 path registry；文档必须把 single writer 写成前置条件，不能承诺 wrapper 自动仲裁。加载普通 snapshot 后 index 未绑定；加载 sync container 后继续绑定原 path。切换 sync path 会全量写。

### `Turbovec.Store`（里程碑 5）

```elixir
{:ok, pid} = Turbovec.Store.start_link(name: :chunks, path: "index.tvim", dim: 1536, bits: 4)
Turbovec.Store.search(pid, query, k: 10)
```

- 进程持有 Index ref
- 启动时若 path 存在则 `load`，否则 `open`
- 终止时可选 `sync`，但 terminate 不覆盖 `:kill`、VM crash 或 shutdown timeout；可靠持久化依赖显式/周期 `sync`
- **不**在 GenServer callback 内执行 search；只用短消息取得 resource handle，再由 caller 调 NIF，避免把整个 search 串行化成邮箱队列

---

## 7. 错误映射

对齐上游 `ConstructError` / `AddError` / `SearchError` / `CalibrateError`。枚举是 `#[non_exhaustive]`，Elixir 必须有兜底。

```elixir
{:error, {:bit_width_out_of_range, bits}}
{:error, {:dim_not_multiple_of_8, dim}}
{:error, {:dim_too_large, dim, max}}
{:error, {:dim_mismatch, existing, got}}
{:error, {:zero_dim}}
{:error, {:vector_buffer_not_multiple_of_dim, vectors_len, dim}}
{:error, {:ids_count_mismatch, expected, got}}
{:error, {:id_already_present, id}}
{:error, {:duplicate_id_in_batch, id}}
{:error, {:invalid_value, vector_index, coord_index, value}}
{:error, {:query_buffer_not_multiple_of_dim, queries_len, dim}}
{:error, {:invalid_query_value, query_index, coord_index, value}}
{:error, {:allowlist_empty}}
{:error, {:unknown_id, id}}
{:error, {:sample_too_small, rows, min}}
{:error, {:sample_buffer_not_multiple_of_dim, sample_len, dim}}
{:error, :degenerate_sample}
{:error, :dim_uncommitted}
{:error, {:io, kind, reason}}
{:error, {:unknown_upstream_error, debug_string}}   # 上游新增变体
```

构造器的上游 `DimNotPositiveMultipleOf8` 可在 Elixir 规范化成 `zero_dim` / `dim_not_multiple_of_8`，但这是 wrapper policy，不是假装一一对应。`CalibrateError` 的 dim mismatch / dim 范围 / invalid value 复用上面的统一 tag。

Rustler 0.38 已在生成的 NIF 边界 `catch_unwind`，意外 panic 会成为 BEAM 的 `:nif_panicked` exception，不再重复包一层并伪装成普通业务错误。预期输入错误必须全部走上游 checked API。panic 若发生在 mutation / 持锁期间，resource 视为 poisoned，不承诺可恢复。

公开 API 采用 Elixir 常见边界：错误 option、类型和非 resource handle 抛 `ArgumentError`；合法类型的数据内容错误、上游错误和 I/O 错误返回 tagged tuple。Elixir integer 无界，所有 id 必须校验 `0..2^64-1`，`k` / dim / byte size / 输出尺寸必须做平台范围与溢出校验。

---

## 8. 必须忠实翻译的上游合同

1. 不调用 `calibrate` 就是纯 TurboQuant；库不会自行拟合
2. 先大量 ingest 再 calibrate 是二次量化，召回会掉
3. 校准样本必须随机代表；排序/聚类前缀会毁掉坐标
4. 分数是内积，随 query 模长变；排序在 query 乘正数时不变（亚正规除外）
5. `sync` 每个 path 只能有一个 writer；这是调用方前置条件，上游 nonce 只做 foreign/stale 检测，不提供互斥
6. 1.0 只读写 v7
7. 零范数向量（`≤ 1e-10`）scale=0，对任意 query 得 0
8. 输入必须有限且 `abs(x) < 1e16`
9. lazy 未提交 dim 与已提交但空 index 的 search / serialize 行为不同；lazy index 不能 `sync`
10. load 后 id→slot map 是 lazy 的；首次 `contains` / `remove` / allowlist search 会 O(n)，`prepare` 可提前完成

---

## 9. 里程碑

实现按此顺序，每步先红后绿。当前仓库停在 **M7 脚手架**（本地 force-build；checksum 在发 Hex 时生成）。

| ID | 内容 | 完成标准 |
|---|---|---|
| **M0** | 计划 + 骨架 | 完成 |
| **M1** | `open` / `add` / `search` / `len` / `dim` | 完成：`turbovec = "1.0"`；checked binary codec；ResourceArc + RwLock；DirtyCpu；effective-k 与 lazy shape 合同；归一化分离 fixture 的 k=1 |
| **M2** | ids / allowlist / `remove` / `contains?` | 完成：重复 id、unknown_id、remove 后 search/allowlist 有测试 |
| **M3** | `write` / `load` / `sync` / `to_bytes` | 完成：DirtyIo/DirtyCpu 分类；snapshot/container、lazy sync、path binding、foreign writer 有测试 |
| **M4** | `calibrate` / `calibration_state` / `prepare` | 完成：ingest 前显式 dim 校准；lazy dim error；未校准与校准状态可区分 |
| **M5** | `Turbovec.Store` | 完成：启动 load/open、caller 侧 search、best-effort terminate sync |
| **M6** | 可选 `Turbovec.Nx` | 完成：`:nx` optional；tensor → packed little-endian binary |
| **M7** | `rustler_precompiled` + hex | 完成脚手架：三目标 + NIF 2.16 workflow；checksum 在打 tag 后生成 |

M1 是最高优先级的 **integration spike**：它尽早验证 binary codec、resource 锁、dirty NIF、rayon 与 OTP 26～28 共存，但不预设它是全项目最大风险。M3 的持久化状态机 / 大对象调度，以及 M7 的跨平台预编译与 ABI / glibc / CPU 兼容同样可能成为更大风险。

M4 虽然后实现，`calibrate/2` 的 shape 合同必须在 M1 前冻结，避免 packed-only API 到 M4 才发现无法支持 ingest 前校准。

---

## 10. 测试计划

- 构造 / bits / dim 校验
- add 批量子弹：重复 id、NaN、长度不对
- 自查询：使用已 L2 normalize、刻意分离的 fixture，4-bit 高维 k=1 命中自己（inner product 下任意原始向量并不保证自命中）
- 与直接 Rust `IdMapIndex` 对比 row-major scores/ids、effective-k、lazy/empty 行为和 checked errors
- allowlist 与 `unknown_id`
- snapshot `write` → `load` 往返；sync container、lazy sync 失败、path binding 与 foreign writer
- 多 process 并发 search，中间穿插 `remove`
- dirty NIF 冒烟：大 add 时普通 process 仍能被调度（弱断言）
- OTP 26～28 下比较 `RAYON_NUM_THREADS=1` / 默认、单调用 / 多并发的吞吐、p95、普通 scheduler 响应和 dirty queue 饱和

不在本仓库重跑上游对 FAISS 的 recall 矩阵。正确性以与 `IdMapIndex` 行为一致为准。

---

## 11. 发布

- 开发期：本机 rustc 现编（本机 1.95 已满足上游 MSRV 1.89）
- 上 hex：`rustler_precompiled`，否则没有 rustc 的用户装不上
- 目标三元组：`aarch64-apple-darwin`、`x86_64-unknown-linux-gnu`、`aarch64-unknown-linux-gnu`
- 只支持 64-bit（与上游 `compile_error!` 一致）
- 预编译验收包含 OTP NIF ABI 矩阵、Linux glibc baseline，并确认产物没有使用构建机专属 `target-cpu=native`

---

## 12. 风险

| 风险 | 处理 |
|---|---|
| O(n) 扫描在极大 n 上变慢 | 文档写清定位；不假装是 HNSW |
| 写锁挡住 search | 大 calibrate / 大 add 会排队；需要在线服务就分多个 Index |
| rayon 过订阅 | 库不改全局 pool；M1 实测后给启动参数建议，不锁库级默认 |
| binary 未对齐 | 强制拷贝，禁止 transmute |
| resource 丢失导致大 drop | M5 Store 拥有；文档强调不要把裸 ref 放进临时 process |
| timeout 后 mutation 结果未知 | 文档声明 dirty NIF 不可取消；业务重试使用 idempotent 协议 |
| 多 writer 互踩 sync path | single writer 作为前置条件；测试 foreign/stale 检测，不把 nonce 宣传成锁 |
| hex 名 `:turbovec` 被占 | 改为 `:turbovec_ex` |

---

## 13. 评审结论（已定）

1. 接受目录名 `turbovec_ex` + app / Hex 名 `:turbovec`；发布前再次确认 Hex 名可用。个人机器路径 `/Volumes/SSD/...` 不是产品合同，不应出现在发布后的开发说明。
2. 第一期只包 `IdMapIndex`。稳定 u64 id 是正确公共抽象，不暴露会被 `swap_remove` 改写的 slot。
3. `Store` / Nx 维持 M5 / M6；但 Store 的非串行调用方式、best-effort terminate sync 和 single-writer 前置条件现在就冻结。
4. 第一期只接受 packed f32/u64 binary，并为小 id / allowlist 提供整数列表便利入口；大输入推荐 binary。Nx 只做可选适配层，不进入 NIF core。
5. `search` 返回 `%{scores, ids, nq, k}`；packed binary 本身不携带 shape，且 `k` 是 effective k，不能退化成会丢元数据的二元组。
6. 默认 `bits: 4`、`k: 10`。保留上游 `k: 0` 和 `k > len` 语义，并检查平台范围和输出尺寸溢出。
7. 不把 rayon 默认设为 1，也不实现 `TURBOVEC_RAYON_THREADS`。只尊重 BEAM 启动前的 `RAYON_NUM_THREADS`，M1 基准后给部署建议。

以上修订进入 PLAN 后可开始 M1；M1 不实现 persistence、calibration、Store 或 Nx。
