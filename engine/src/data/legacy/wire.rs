//! Stream protobuf envelopes by declared length. Only one chapter record
//! needs to be contiguous for the historical IReader page decoder.
use super::{Field, INVALID, LIMIT, MIB};
use prost::encoding::{WireType, decode_key, decode_varint};
use std::io::{BufRead, Read};

pub(super) const CHAPTER_RECORD: usize = 9 * MIB;

fn varint(input: &mut dyn BufRead) -> Result<([u8; 10], usize), String> {
    let mut encoded = [0; 10];
    for (index, byte) in encoded.iter_mut().enumerate() {
        input
            .read_exact(std::slice::from_mut(byte))
            .map_err(|_| INVALID)?;
        if *byte < 128 {
            return Ok((encoded, index + 1));
        }
    }
    Err(INVALID.into())
}

pub(super) enum Header {
    Integer(i64),
    Float(f32),
    Bytes(u64),
}

impl Header {
    pub(super) fn next(input: &mut dyn BufRead) -> Result<Option<(u32, Self)>, String> {
        if input.fill_buf().map_err(|_| INVALID)?.is_empty() {
            return Ok(None);
        }
        let (bytes, size) = varint(input)?;
        let (tag, kind) = decode_key(&mut &bytes[..size]).map_err(|_| INVALID)?;
        let header = match kind {
            WireType::Varint | WireType::LengthDelimited => {
                let (bytes, size) = varint(input)?;
                let number = decode_varint(&mut &bytes[..size]).map_err(|_| INVALID)?;
                if kind == WireType::Varint {
                    Self::Integer(number as i64)
                } else {
                    Self::Bytes(number)
                }
            }
            WireType::ThirtyTwoBit => {
                let mut bytes = [0; 4];
                input.read_exact(&mut bytes).map_err(|_| INVALID)?;
                Self::Float(f32::from_le_bytes(bytes))
            }
            _ => return Err(INVALID.into()),
        };
        Ok(Some((tag, header)))
    }

    pub(super) fn field<'a>(
        self,
        input: &mut dyn BufRead,
        buffer: &'a mut Vec<u8>,
        limit: usize,
    ) -> Result<Field<'a>, String> {
        Ok(match self {
            Self::Integer(n) => Field::Int(n),
            Self::Float(n) => Field::Float(n),
            Self::Bytes(len) => {
                if len > limit as u64 {
                    return Err(LIMIT.into());
                }
                buffer.resize(len as usize, 0);
                input.read_exact(buffer).map_err(|_| INVALID)?;
                Field::Bytes(buffer)
            }
        })
    }

    pub(super) fn nested(
        self,
        input: &mut dyn BufRead,
        read: impl FnOnce(&mut dyn BufRead) -> Result<(), String>,
    ) -> Result<(), String> {
        let Self::Bytes(len) = self else {
            return Err(INVALID.into());
        };
        let mut record = input.take(len);
        read(&mut record)?;
        if record.limit() != 0 {
            return Err(INVALID.into());
        }
        Ok(())
    }
}
