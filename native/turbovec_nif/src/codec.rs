//! Little-endian packed `f32` / `u64` codecs.
//!
//! Elixir binaries are not 4-byte aligned. Always copy with `from_le_bytes`
//! / `to_le_bytes`; never transmute.

use rustler::{Binary, Env, NewBinary};

use crate::atoms;
use crate::error::{error_tuple, NifTerm};

pub fn decode_f32le<'a>(env: Env<'a>, binary: Binary<'_>) -> Result<Vec<f32>, NifTerm<'a>> {
    let bytes = binary.as_slice();
    if bytes.len() % 4 != 0 {
        return Err(error_tuple(
            env,
            (
                atoms::binary_length_not_multiple(),
                bytes.len() as u64,
                4_u64,
            ),
        ));
    }

    let mut out = Vec::with_capacity(bytes.len() / 4);
    for chunk in bytes.chunks_exact(4) {
        let mut word = [0u8; 4];
        word.copy_from_slice(chunk);
        out.push(f32::from_le_bytes(word));
    }
    Ok(out)
}

pub fn decode_u64le<'a>(env: Env<'a>, binary: Binary<'_>) -> Result<Vec<u64>, NifTerm<'a>> {
    let bytes = binary.as_slice();
    if bytes.len() % 8 != 0 {
        return Err(error_tuple(
            env,
            (
                atoms::binary_length_not_multiple(),
                bytes.len() as u64,
                8_u64,
            ),
        ));
    }

    let mut out = Vec::with_capacity(bytes.len() / 8);
    for chunk in bytes.chunks_exact(8) {
        let mut word = [0u8; 8];
        word.copy_from_slice(chunk);
        out.push(u64::from_le_bytes(word));
    }
    Ok(out)
}

pub fn encode_f32le<'a>(env: Env<'a>, values: &[f32]) -> Result<Binary<'a>, NifTerm<'a>> {
    let nbytes = values
        .len()
        .checked_mul(4)
        .ok_or_else(|| error_tuple(env, atoms::output_size_overflow()))?;
    let mut binary = NewBinary::new(env, nbytes);
    let dest = binary.as_mut_slice();
    for (index, value) in values.iter().enumerate() {
        let offset = index * 4;
        dest[offset..offset + 4].copy_from_slice(&value.to_le_bytes());
    }
    Ok(binary.into())
}

pub fn encode_u64le<'a>(env: Env<'a>, values: &[u64]) -> Result<Binary<'a>, NifTerm<'a>> {
    let nbytes = values
        .len()
        .checked_mul(8)
        .ok_or_else(|| error_tuple(env, atoms::output_size_overflow()))?;
    let mut binary = NewBinary::new(env, nbytes);
    let dest = binary.as_mut_slice();
    for (index, value) in values.iter().enumerate() {
        let offset = index * 8;
        dest[offset..offset + 8].copy_from_slice(&value.to_le_bytes());
    }
    Ok(binary.into())
}

pub fn usize_from_u64<'a>(
    _env: Env<'a>,
    value: u64,
    on_overflow: impl FnOnce() -> NifTerm<'a>,
) -> Result<usize, NifTerm<'a>> {
    usize::try_from(value).map_err(|_| on_overflow())
}
