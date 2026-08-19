//! Map upstream `#[non_exhaustive]` errors onto the PLAN.md tagged tuples.

use rustler::{Encoder, Env, Term};
use turbovec::{AddError, CalibrateError, ConstructError, SearchError};

use crate::atoms;

pub type NifTerm<'a> = Term<'a>;

/// BEAM floats cannot represent NaN / Inf. Finite values stay as floats;
/// non-finite coordinates become atoms so the tagged error can still encode.
fn encode_coord(value: f32) -> impl Encoder {
    if value.is_nan() {
        CoordValue::Nan
    } else if value.is_infinite() && value.is_sign_positive() {
        CoordValue::Infinity
    } else if value.is_infinite() {
        CoordValue::NegInfinity
    } else {
        CoordValue::Finite(value)
    }
}

enum CoordValue {
    Finite(f32),
    Nan,
    Infinity,
    NegInfinity,
}

impl Encoder for CoordValue {
    fn encode<'a>(&self, env: Env<'a>) -> Term<'a> {
        match self {
            CoordValue::Finite(value) => value.encode(env),
            CoordValue::Nan => atoms::nan().encode(env),
            CoordValue::Infinity => atoms::infinity().encode(env),
            CoordValue::NegInfinity => atoms::neg_infinity().encode(env),
        }
    }
}

pub fn ok_tuple<'a>(env: Env<'a>, value: impl Encoder) -> NifTerm<'a> {
    (atoms::ok(), value).encode(env)
}

pub fn error_tuple<'a>(env: Env<'a>, reason: impl Encoder) -> NifTerm<'a> {
    (atoms::error(), reason).encode(env)
}

pub fn lock_poisoned(env: Env<'_>) -> NifTerm<'_> {
    error_tuple(env, atoms::lock_poisoned())
}

pub fn construct_error(env: Env<'_>, err: ConstructError) -> NifTerm<'_> {
    match err {
        ConstructError::BitWidthOutOfRange(bits) => {
            error_tuple(env, (atoms::bit_width_out_of_range(), bits as u64))
        }
        ConstructError::DimNotPositiveMultipleOf8(dim) => {
            if dim == 0 {
                error_tuple(env, (atoms::zero_dim(),))
            } else {
                error_tuple(env, (atoms::dim_not_multiple_of_8(), dim as u64))
            }
        }
        ConstructError::DimTooLarge { dim, max } => {
            error_tuple(env, (atoms::dim_too_large(), dim as u64, max as u64))
        }
        other => unknown_upstream(env, &other),
    }
}

pub fn add_error(env: Env<'_>, err: AddError) -> NifTerm<'_> {
    match err {
        AddError::DimMismatch { existing, got } => {
            error_tuple(env, (atoms::dim_mismatch(), existing as u64, got as u64))
        }
        AddError::DimNotMultipleOf8(dim) => {
            error_tuple(env, (atoms::dim_not_multiple_of_8(), dim as u64))
        }
        AddError::DimTooLarge { dim, max } => {
            error_tuple(env, (atoms::dim_too_large(), dim as u64, max as u64))
        }
        AddError::VectorBufferNotMultipleOfDim { vectors_len, dim } => error_tuple(
            env,
            (
                atoms::vector_buffer_not_multiple_of_dim(),
                vectors_len as u64,
                dim as u64,
            ),
        ),
        AddError::ZeroDim => error_tuple(env, (atoms::zero_dim(),)),
        AddError::IdsCountMismatch { expected, got } => error_tuple(
            env,
            (atoms::ids_count_mismatch(), expected as u64, got as u64),
        ),
        AddError::IdAlreadyPresent(id) => error_tuple(env, (atoms::id_already_present(), id)),
        AddError::DuplicateIdInBatch(id) => error_tuple(env, (atoms::duplicate_id_in_batch(), id)),
        AddError::InvalidInputValue {
            vector_index,
            coord_index,
            value,
        } => error_tuple(
            env,
            (
                atoms::invalid_value(),
                vector_index as u64,
                coord_index as u64,
                encode_coord(value),
            ),
        ),
        other => unknown_upstream(env, &other),
    }
}

pub fn search_error(env: Env<'_>, err: SearchError) -> NifTerm<'_> {
    match err {
        SearchError::AllowlistEmpty => error_tuple(env, (atoms::allowlist_empty(),)),
        SearchError::UnknownId(id) => error_tuple(env, (atoms::unknown_id(), id)),
        SearchError::QueryBufferNotMultipleOfDim { queries_len, dim } => error_tuple(
            env,
            (
                atoms::query_buffer_not_multiple_of_dim(),
                queries_len as u64,
                dim as u64,
            ),
        ),
        SearchError::InvalidQueryValue {
            query_index,
            coord_index,
            value,
        } => error_tuple(
            env,
            (
                atoms::invalid_query_value(),
                query_index as u64,
                coord_index as u64,
                encode_coord(value),
            ),
        ),
        other => unknown_upstream(env, &other),
    }
}

pub fn calibrate_error(env: Env<'_>, err: CalibrateError) -> NifTerm<'_> {
    match err {
        CalibrateError::SampleTooSmall { rows, min } => {
            error_tuple(env, (atoms::sample_too_small(), rows as u64, min as u64))
        }
        CalibrateError::DimMismatch { existing, got } => {
            error_tuple(env, (atoms::dim_mismatch(), existing as u64, got as u64))
        }
        CalibrateError::ZeroDim => error_tuple(env, (atoms::zero_dim(),)),
        CalibrateError::DimNotMultipleOf8(dim) => {
            error_tuple(env, (atoms::dim_not_multiple_of_8(), dim as u64))
        }
        CalibrateError::DimTooLarge { dim, max } => {
            error_tuple(env, (atoms::dim_too_large(), dim as u64, max as u64))
        }
        CalibrateError::SampleBufferNotMultipleOfDim { sample_len, dim } => error_tuple(
            env,
            (
                atoms::sample_buffer_not_multiple_of_dim(),
                sample_len as u64,
                dim as u64,
            ),
        ),
        CalibrateError::DegenerateSample => error_tuple(env, atoms::degenerate_sample()),
        CalibrateError::InvalidInputValue {
            vector_index,
            coord_index,
            value,
        } => error_tuple(
            env,
            (
                atoms::invalid_value(),
                vector_index as u64,
                coord_index as u64,
                encode_coord(value),
            ),
        ),
        other => unknown_upstream(env, &other),
    }
}

pub fn io_error<'a>(env: Env<'a>, err: std::io::Error) -> NifTerm<'a> {
    error_tuple(
        env,
        (
            atoms::io(),
            io_kind_atom(err.kind()),
            err.to_string(),
        ),
    )
}

fn io_kind_atom(kind: std::io::ErrorKind) -> rustler::Atom {
    use std::io::ErrorKind;

    match kind {
        ErrorKind::NotFound => atoms::not_found(),
        ErrorKind::PermissionDenied => atoms::permission_denied(),
        ErrorKind::ConnectionRefused => atoms::connection_refused(),
        ErrorKind::ConnectionReset => atoms::connection_reset(),
        ErrorKind::HostUnreachable => atoms::host_unreachable(),
        ErrorKind::NetworkUnreachable => atoms::network_unreachable(),
        ErrorKind::ConnectionAborted => atoms::connection_aborted(),
        ErrorKind::NotConnected => atoms::not_connected(),
        ErrorKind::AddrInUse => atoms::addr_in_use(),
        ErrorKind::AddrNotAvailable => atoms::addr_not_available(),
        ErrorKind::NetworkDown => atoms::network_down(),
        ErrorKind::BrokenPipe => atoms::broken_pipe(),
        ErrorKind::AlreadyExists => atoms::already_exists(),
        ErrorKind::WouldBlock => atoms::would_block(),
        ErrorKind::NotADirectory => atoms::not_a_directory(),
        ErrorKind::IsADirectory => atoms::is_a_directory(),
        ErrorKind::DirectoryNotEmpty => atoms::directory_not_empty(),
        ErrorKind::ReadOnlyFilesystem => atoms::read_only_filesystem(),
        ErrorKind::StaleNetworkFileHandle => atoms::stale_network_file_handle(),
        ErrorKind::InvalidInput => atoms::invalid_input(),
        ErrorKind::InvalidData => atoms::invalid_data(),
        ErrorKind::TimedOut => atoms::timed_out(),
        ErrorKind::WriteZero => atoms::write_zero(),
        ErrorKind::StorageFull => atoms::storage_full(),
        ErrorKind::NotSeekable => atoms::not_seekable(),
        ErrorKind::QuotaExceeded => atoms::quota_exceeded(),
        ErrorKind::FileTooLarge => atoms::file_too_large(),
        ErrorKind::ResourceBusy => atoms::resource_busy(),
        ErrorKind::ExecutableFileBusy => atoms::executable_file_busy(),
        ErrorKind::Deadlock => atoms::dead_lock(),
        ErrorKind::CrossesDevices => atoms::cross_es_link(),
        ErrorKind::TooManyLinks => atoms::too_many_links(),
        ErrorKind::InvalidFilename => atoms::invalid_filename(),
        ErrorKind::ArgumentListTooLong => atoms::argument_list_too_long(),
        ErrorKind::Interrupted => atoms::interrupted(),
        ErrorKind::Unsupported => atoms::unsupported(),
        ErrorKind::UnexpectedEof => atoms::unexpected_eof(),
        ErrorKind::OutOfMemory => atoms::out_of_memory(),
        ErrorKind::Other => atoms::other(),
        _ => atoms::other(),
    }
}

fn unknown_upstream<'a>(env: Env<'a>, err: &impl std::fmt::Debug) -> NifTerm<'a> {
    error_tuple(env, (atoms::unknown_upstream_error(), format!("{err:?}")))
}
