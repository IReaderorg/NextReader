//! The synthesizer passes the exact payload length and a bounded prefix. PCM
//! sample values have no structural restrictions after the final data header.
use super::speech_service::SpeechMetadata;

pub(crate) const MAX_WAVE: usize = 6 * 1024 * 1024;
pub(crate) const MAX_HEADER: usize = 64 * 1024 + 8;
const MAX_CHUNKS: usize = 64;

pub fn validate(header: &[u8], size: u32) -> Result<(), String> {
    inspect(header, size as usize)
        .map(|_| ())
        .ok_or_else(|| "audio.invalid".into())
}

pub fn validate_payload(bytes: &[u8]) -> Result<SpeechMetadata, String> {
    inspect(&bytes[..bytes.len().min(MAX_HEADER)], bytes.len())
        .ok_or_else(|| "audio.invalid".into())
}

fn inspect(data: &[u8], size: usize) -> Option<SpeechMetadata> {
    if !(44..=MAX_WAVE).contains(&size) || data.len() != size.min(MAX_HEADER) {
        return None;
    }
    let word = |i: usize| {
        Some(usize::from(u16::from_le_bytes(
            *data.get(i..)?.first_chunk()?,
        )))
    };
    let long = |i: usize| Some(u32::from_le_bytes(*data.get(i..)?.first_chunk()?) as usize);
    if data.get(..4)? != b"RIFF" || long(4)? != size - 8 || data.get(8..12)? != b"WAVE" {
        return None;
    }
    let mut start = 12;
    let mut format = None;
    for _ in 0..MAX_CHUNKS {
        let tag = data.get(start..start + 4)?;
        let len = long(start + 4)?;
        let body = start + 8;
        if len > size.checked_sub(body)? {
            return None;
        }
        match tag {
            b"fmt " => {
                if format.is_some() || len < 16 || word(body)? != 1 || word(body + 14)? != 16 {
                    return None;
                }
                let channels = word(body + 2)?;
                let rate = long(body + 4)?;
                if !(1..=2).contains(&channels) || !(8000..=96000).contains(&rate) {
                    return None;
                }
                let block = channels * 2;
                let bytes_per_second = rate * block;
                if long(body + 8)? != bytes_per_second || word(body + 12)? != block {
                    return None;
                }
                format = Some((channels, rate, block, bytes_per_second));
            }
            b"data" => {
                let (channels, rate, block, bytes_per_second) = format?;
                return (len != 0
                    && len.is_multiple_of(block)
                    && len <= 90 * bytes_per_second
                    && body + len == size)
                    .then_some(SpeechMetadata {
                        sample_rate: rate as u32,
                        channels: channels as u32,
                        bits_per_sample: 16,
                        duration_seconds: len as f64 / bytes_per_second as f64,
                        bytes: size as u32,
                    });
            }
            _ => {}
        }
        // Unknown RIFF chunks are padded to a multiple of two.
        start = body + len + (len & 1);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn chunk(out: &mut Vec<u8>, tag: &[u8; 4], bytes: &[u8]) {
        out.extend_from_slice(tag);
        out.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
        out.extend_from_slice(bytes);
        if bytes.len() % 2 == 1 {
            out.push(0);
        }
    }

    fn pcm(bytes: usize, metadata: impl FnOnce(&mut Vec<u8>)) -> Vec<u8> {
        let mut out = b"RIFF\0\0\0\0WAVE".to_vec();
        chunk(
            &mut out,
            b"fmt ",
            &[1, 0, 1, 0, 0x40, 0x1f, 0, 0, 0x80, 0x3e, 0, 0, 2, 0, 16, 0],
        );
        metadata(&mut out);
        chunk(&mut out, b"data", &vec![0; bytes]);
        let n = (out.len() - 8) as u32;
        out[4..8].copy_from_slice(&n.to_le_bytes());
        out
    }

    fn check(payload: &[u8]) -> bool {
        validate(
            &payload[..payload.len().min(MAX_HEADER)],
            payload.len() as u32,
        )
        .is_ok()
    }

    #[test]
    fn bounded_16_bit_pcm_accepts_padded_metadata_and_exactly_ninety_seconds() {
        let valid = pcm(8000 * 2 * 90, |out| chunk(out, b"JUNK", b"odd"));
        assert!(check(&valid));
        let metadata = validate_payload(&valid).expect("PCM metadata");
        assert_eq!(metadata.sample_rate, 8_000);
        assert_eq!(metadata.duration_seconds, 90.0);
        assert_eq!(metadata.bytes as usize, valid.len());
        assert!(!check(&pcm(8000 * 2 * 90 + 2, |_| {})));
        let mut trailing = pcm(20, |_| {});
        chunk(&mut trailing, b"JUNK", b"surplus");
        let len = (trailing.len() - 8) as u32;
        trailing[4..8].copy_from_slice(&len.to_le_bytes());
        assert!(!check(&trailing));
    }

    #[test]
    fn reject_hidden_or_extra_format_chunks_and_bounded_offsets() {
        assert!(!check(&pcm(2, |out| {
            let duplicate = out[12..].to_vec();
            out.extend(duplicate);
        })));
        assert!(check(&pcm(2, |out| for _ in 0..62 {
            chunk(out, b"JUNK", &[]);
        })));
        assert!(!check(&pcm(2, |out| for _ in 0..63 {
            chunk(out, b"JUNK", &[]);
        })));
        assert!(check(&pcm(2, |out| chunk(
            out,
            b"JUNK",
            &vec![0; 65536 - 44]
        ))));
        assert!(!check(&pcm(2, |out| chunk(
            out,
            b"JUNK",
            &vec![0; 65536 - 42]
        ))));
        let valid = pcm(100, |_| {});
        for i in 0..valid.len() {
            assert!(!check(&valid[..i]));
        }
    }
}
