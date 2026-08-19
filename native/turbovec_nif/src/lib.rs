//! Rustler NIF wrapping `turbovec::IdMapIndex`.
//!
//! See the repo-root `PLAN.md` for the Elixir contract.

mod atoms;
mod codec;
mod error;

use rustler::{Binary, Encoder, Env, Resource, ResourceArc};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, AtomicU8, Ordering};
use std::sync::RwLock;
use turbovec::io::Durability;
use turbovec::CalibrationState;
use turbovec::IdMapIndex;

use crate::codec::{decode_f32le, decode_u64le, encode_f32le, encode_u64le, usize_from_u64};
use crate::error::{
    add_error, calibrate_error, construct_error, error_tuple, io_error, lock_poisoned, ok_tuple,
    search_error, NifTerm,
};

const META_NONE: u64 = u64::MAX;
const CALIB_UNCALIBRATED: u8 = 0;
const CALIB_CALIBRATED: u8 = 1;
const CALIB_UNKNOWN: u8 = 2;
const V7_MAGIC: &[u8] = b"TV7\0";
const V7_NONCE_OFFSET: usize = 11;

struct IndexResource {
    inner: RwLock<IdMapIndex>,
    len: AtomicU64,
    dim: AtomicU64,
    bit_width: AtomicU64,
    calibration: AtomicU8,
}

impl IndexResource {
    fn new(index: IdMapIndex) -> ResourceArc<Self> {
        let resource = Self {
            len: AtomicU64::new(index.len() as u64),
            dim: AtomicU64::new(index.dim_opt().map(|dim| dim as u64).unwrap_or(META_NONE)),
            bit_width: AtomicU64::new(index.bit_width() as u64),
            calibration: AtomicU8::new(calibration_tag(index.calibration_state())),
            inner: RwLock::new(index),
        };
        ResourceArc::new(resource)
    }

    fn refresh_meta(&self, index: &IdMapIndex) {
        self.len.store(index.len() as u64, Ordering::Release);
        self.dim.store(
            index.dim_opt().map(|dim| dim as u64).unwrap_or(META_NONE),
            Ordering::Release,
        );
        self.bit_width
            .store(index.bit_width() as u64, Ordering::Release);
        self.calibration
            .store(calibration_tag(index.calibration_state()), Ordering::Release);
    }

    fn require_live<'a>(&self, env: Env<'a>) -> Result<(), NifTerm<'a>> {
        if self.inner.is_poisoned() {
            Err(lock_poisoned(env))
        } else {
            Ok(())
        }
    }
}

fn calibration_tag(state: CalibrationState) -> u8 {
    match state {
        CalibrationState::Uncalibrated => CALIB_UNCALIBRATED,
        CalibrationState::Calibrated => CALIB_CALIBRATED,
        _ => CALIB_UNKNOWN,
    }
}

fn snapshot_bytes_or_error<'a>(env: Env<'a>, bytes: &[u8]) -> Result<(), NifTerm<'a>> {
    if bytes.len() >= V7_NONCE_OFFSET + 8 && bytes.starts_with(V7_MAGIC) {
        let nonce = u64::from_le_bytes(bytes[V7_NONCE_OFFSET..V7_NONCE_OFFSET + 8].try_into().unwrap());
        if nonce != 0 {
            return Err(error_tuple(
                env,
                (
                    atoms::io(),
                    atoms::invalid_data(),
                    "v7 sync container is not accepted by from_bytes; use load/1",
                ),
            ));
        }
    }
    Ok(())
}

fn empty_search_result<'a>(env: Env<'a>) -> NifTerm<'a> {
    encode_search_result(env, &[], &[], 0, 0)
}

fn encode_search_result<'a>(
    env: Env<'a>,
    scores: &[f32],
    ids: &[u64],
    nq: usize,
    effective_k: usize,
) -> NifTerm<'a> {
    let scores = match encode_f32le(env, scores) {
        Ok(scores) => scores,
        Err(term) => return term,
    };
    let ids = match encode_u64le(env, ids) {
        Ok(ids) => ids,
        Err(term) => return term,
    };
    let map = rustler::term_map!(env, {
        atoms::scores() => scores,
        atoms::ids() => ids,
        atoms::nq() => nq as u64,
        atoms::k() => effective_k as u64,
    });
    ok_tuple(env, map)
}

fn check_search_output_size<'a>(
    env: Env<'a>,
    nq: usize,
    effective_k: usize,
) -> Result<(), NifTerm<'a>> {
    let cells = nq
        .checked_mul(effective_k)
        .ok_or_else(|| error_tuple(env, atoms::output_size_overflow()))?;
    let _scores = cells
        .checked_mul(4)
        .ok_or_else(|| error_tuple(env, atoms::output_size_overflow()))?;
    let _ids = cells
        .checked_mul(8)
        .ok_or_else(|| error_tuple(env, atoms::output_size_overflow()))?;
    Ok(())
}

#[rustler::resource_impl]
impl Resource for IndexResource {}

#[rustler::nif]
fn nif_info() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

#[rustler::nif]
fn open<'a>(env: Env<'a>, dim: Option<u64>, bits: u64) -> NifTerm<'a> {
    let bits = match usize_from_u64(env, bits, || {
        error_tuple(env, (atoms::bit_width_out_of_range(), bits))
    }) {
        Ok(bits) => bits,
        Err(term) => return term,
    };

    let index = match dim {
        None => IdMapIndex::new_lazy(bits),
        Some(dim) => {
            let dim = match usize_from_u64(env, dim, || {
                error_tuple(env, (atoms::dim_too_large(), dim, u64::MAX))
            }) {
                Ok(dim) => dim,
                Err(term) => return term,
            };
            IdMapIndex::new(dim, bits)
        }
    };

    match index {
        Ok(index) => ok_tuple(env, IndexResource::new(index)),
        Err(err) => construct_error(env, err),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn add<'a>(
    env: Env<'a>,
    resource: ResourceArc<IndexResource>,
    vectors: Binary<'a>,
    ids: Binary<'a>,
) -> NifTerm<'a> {
    let vectors = match decode_f32le(env, vectors) {
        Ok(vectors) => vectors,
        Err(term) => return term,
    };
    let ids = match decode_u64le(env, ids) {
        Ok(ids) => ids,
        Err(term) => return term,
    };

    let mut index = match resource.inner.write() {
        Ok(index) => index,
        Err(_) => return lock_poisoned(env),
    };

    let dim = match index.dim_opt() {
        Some(dim) => dim,
        None if ids.is_empty() && vectors.is_empty() => return atoms::ok().encode(env),
        None if ids.is_empty() => {
            return error_tuple(
                env,
                (
                    atoms::vector_buffer_not_multiple_of_dim(),
                    vectors.len() as u64,
                    0_u64,
                ),
            );
        }
        None => {
            if vectors.len() % ids.len() != 0 {
                return error_tuple(
                    env,
                    (
                        atoms::vector_buffer_not_multiple_of_dim(),
                        vectors.len() as u64,
                        0_u64,
                    ),
                );
            }
            vectors.len() / ids.len()
        }
    };

    match index.add_with_ids_2d(&vectors, dim, &ids) {
        Ok(()) => {
            resource.refresh_meta(&index);
            atoms::ok().encode(env)
        }
        Err(err) => add_error(env, err),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn search<'a>(
    env: Env<'a>,
    resource: ResourceArc<IndexResource>,
    queries: Binary<'a>,
    k: u64,
    allowlist: Option<Binary<'a>>,
) -> NifTerm<'a> {
    if let Err(term) = resource.require_live(env) {
        return term;
    }

    // Uncommitted lazy indexes return the empty `{nq: 0, k: 0}` result
    // without inspecting query or allowlist. Dim only transitions
    // None → Some, so this preflight is safe; we still recheck under
    // the read lock.
    if resource.dim.load(Ordering::Acquire) == META_NONE {
        return empty_search_result(env);
    }

    let queries = match decode_f32le(env, queries) {
        Ok(queries) => queries,
        Err(term) => return term,
    };
    let allowlist = match allowlist {
        None => None,
        Some(binary) => match decode_u64le(env, binary) {
            Ok(ids) => Some(ids),
            Err(term) => return term,
        },
    };
    let k = match usize_from_u64(env, k, || {
        error_tuple(env, (atoms::k_out_of_range(), k))
    }) {
        Ok(k) => k,
        Err(term) => return term,
    };

    let (scores, ids, nq, effective_k) = {
        let index = match resource.inner.read() {
            Ok(index) => index,
            Err(_) => return lock_poisoned(env),
        };

        let Some(dim) = index.dim_opt() else {
            return empty_search_result(env);
        };

        if queries.len() % dim == 0 {
            let nq = queries.len() / dim;
            let live = index.len();
            let allowed = allowlist.as_ref().map(|ids| ids.len()).unwrap_or(live);
            let effective_k = k.min(live).min(allowed);
            if let Err(term) = check_search_output_size(env, nq, effective_k) {
                return term;
            }
        }

        match index.try_search_with_allowlist(&queries, k, allowlist.as_deref()) {
            Ok(results) => (results.scores, results.ids, results.nq, results.k),
            Err(err) => return search_error(env, err),
        }
    };

    encode_search_result(env, &scores, &ids, nq, effective_k)
}

#[rustler::nif(schedule = "DirtyCpu")]
fn remove<'a>(env: Env<'a>, resource: ResourceArc<IndexResource>, id: u64) -> NifTerm<'a> {
    match resource.inner.write() {
        Ok(mut index) => {
            let removed = index.remove(id);
            if removed {
                resource.refresh_meta(&index);
            }
            removed.encode(env)
        }
        Err(_) => lock_poisoned(env),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn contains<'a>(env: Env<'a>, resource: ResourceArc<IndexResource>, id: u64) -> NifTerm<'a> {
    match resource.inner.read() {
        Ok(index) => index.contains(id).encode(env),
        Err(_) => lock_poisoned(env),
    }
}

#[rustler::nif(schedule = "DirtyIo")]
fn write<'a>(
    env: Env<'a>,
    resource: ResourceArc<IndexResource>,
    path: String,
    durable: bool,
) -> NifTerm<'a> {
    let durability = if durable {
        Durability::Durable
    } else {
        Durability::Fast
    };
    let path = PathBuf::from(path);

    match resource.inner.read() {
        Ok(index) => match index.write_with_durability(&path, durability) {
            Ok(()) => atoms::ok().encode(env),
            Err(err) => io_error(env, err),
        },
        Err(_) => lock_poisoned(env),
    }
}

#[rustler::nif(schedule = "DirtyIo")]
fn load<'a>(env: Env<'a>, path: String) -> NifTerm<'a> {
    match IdMapIndex::load(PathBuf::from(path)) {
        Ok(index) => ok_tuple(env, IndexResource::new(index)),
        Err(err) => io_error(env, err),
    }
}

#[rustler::nif(schedule = "DirtyIo")]
fn sync<'a>(env: Env<'a>, resource: ResourceArc<IndexResource>, path: String) -> NifTerm<'a> {
    let path = PathBuf::from(path);
    match resource.inner.write() {
        Ok(mut index) => match index.sync(&path) {
            Ok(()) => atoms::ok().encode(env),
            Err(err) => io_error(env, err),
        },
        Err(_) => lock_poisoned(env),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn to_bytes<'a>(env: Env<'a>, resource: ResourceArc<IndexResource>) -> NifTerm<'a> {
    let bytes = match resource.inner.read() {
        Ok(index) => index.to_bytes(),
        Err(_) => return lock_poisoned(env),
    };

    let mut binary = rustler::NewBinary::new(env, bytes.len());
    binary.as_mut_slice().copy_from_slice(&bytes);
    ok_tuple(env, Binary::from(binary))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn from_bytes<'a>(env: Env<'a>, bytes: Binary<'a>) -> NifTerm<'a> {
    if let Err(term) = snapshot_bytes_or_error(env, bytes.as_slice()) {
        return term;
    }

    match IdMapIndex::from_bytes(bytes.as_slice()) {
        Ok(index) => ok_tuple(env, IndexResource::new(index)),
        Err(err) => io_error(env, err),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn calibrate<'a>(
    env: Env<'a>,
    resource: ResourceArc<IndexResource>,
    sample: Binary<'a>,
) -> NifTerm<'a> {
    if let Err(term) = resource.require_live(env) {
        return term;
    }
    if resource.dim.load(Ordering::Acquire) == META_NONE {
        return error_tuple(env, atoms::dim_uncommitted());
    }

    let sample = match decode_f32le(env, sample) {
        Ok(sample) => sample,
        Err(term) => return term,
    };

    let mut index = match resource.inner.write() {
        Ok(index) => index,
        Err(_) => return lock_poisoned(env),
    };

    let Some(dim) = index.dim_opt() else {
        return error_tuple(env, atoms::dim_uncommitted());
    };

    match index.calibrate_2d(&sample, dim) {
        Ok(()) => {
            resource.refresh_meta(&index);
            atoms::ok().encode(env)
        }
        Err(err) => calibrate_error(env, err),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn prepare<'a>(env: Env<'a>, resource: ResourceArc<IndexResource>) -> NifTerm<'a> {
    match resource.inner.read() {
        Ok(index) => {
            index.prepare();
            atoms::ok().encode(env)
        }
        Err(_) => lock_poisoned(env),
    }
}

#[rustler::nif]
fn calibration_state<'a>(env: Env<'a>, resource: ResourceArc<IndexResource>) -> NifTerm<'a> {
    if let Err(term) = resource.require_live(env) {
        return term;
    }
    match resource.calibration.load(Ordering::Acquire) {
        CALIB_UNCALIBRATED => atoms::uncalibrated().encode(env),
        CALIB_CALIBRATED => atoms::calibrated().encode(env),
        _ => error_tuple(
            env,
            (
                atoms::unknown_upstream_error(),
                "unknown calibration state",
            ),
        ),
    }
}

#[rustler::nif]
fn len<'a>(env: Env<'a>, resource: ResourceArc<IndexResource>) -> NifTerm<'a> {
    if let Err(term) = resource.require_live(env) {
        return term;
    }
    resource.len.load(Ordering::Acquire).encode(env)
}

#[rustler::nif]
fn dim<'a>(env: Env<'a>, resource: ResourceArc<IndexResource>) -> NifTerm<'a> {
    if let Err(term) = resource.require_live(env) {
        return term;
    }
    match resource.dim.load(Ordering::Acquire) {
        META_NONE => Option::<u64>::None.encode(env),
        dim => Some(dim).encode(env),
    }
}

#[rustler::nif]
fn bit_width<'a>(env: Env<'a>, resource: ResourceArc<IndexResource>) -> NifTerm<'a> {
    if let Err(term) = resource.require_live(env) {
        return term;
    }
    resource.bit_width.load(Ordering::Acquire).encode(env)
}

rustler::init!("Elixir.Turbovec.Native");
