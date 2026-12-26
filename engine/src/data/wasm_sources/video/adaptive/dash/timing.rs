use super::{
    INVALID, LIMIT, MAX_SEGMENTS, Node, Presentation, UNSUPPORTED, attribute, children, one,
};

pub(super) fn duration(raw: &str) -> Result<u64, String> {
    let mut rest = raw.strip_prefix("PT").ok_or(UNSUPPORTED)?;
    if rest.is_empty() || rest.len() > 64 {
        return Err(INVALID.into());
    }
    let mut seconds = 0.0;
    for (unit, multiplier) in [('H', 3600.0), ('M', 60.0), ('S', 1.0)] {
        if let Some((number, tail)) = rest.split_once(unit) {
            if !number.bytes().all(|c| c.is_ascii_digit() || c == b'.') {
                return Err(INVALID.into());
            }
            let value = number.parse::<f64>().map_err(|_| INVALID)?;
            seconds += value * multiplier;
            rest = tail;
        }
    }
    if !rest.is_empty() || !(0.0..=315_576_000.0).contains(&seconds) {
        return Err(INVALID.into());
    }
    Ok((seconds * 1000.0).round() as u64)
}

fn scale(value: u64, multiplier: u64, divisor: u64) -> Result<u64, String> {
    let ticks = u128::from(value) * u128::from(multiplier) / u128::from(divisor);
    u64::try_from(ticks).map_err(|_| LIMIT.into())
}

fn integer(s: &str) -> Result<u64, String> {
    s.parse().map_err(|_| INVALID.into())
}

pub(super) struct Stamp {
    pub number: u64,
    pub time: u64,
    pub start: u64,
    pub length: u64,
}

pub(super) struct Timeline {
    pub offset_ms: u64,
    pub stamps: Vec<Stamp>,
}

struct Times {
    scale: u64,
    offset: u64,
    first: u64,
    stamps: Vec<Stamp>,
}

impl Times {
    fn push(&mut self, time: u64, duration: u64, i: u64) -> Result<(), String> {
        if self.stamps.len() >= MAX_SEGMENTS || time < self.offset {
            return Err(LIMIT.into());
        }
        let relative = time - self.offset;
        let start = scale(relative, 1000, self.scale)?;
        let end = scale(
            relative.checked_add(duration).ok_or(LIMIT)?,
            1000,
            self.scale,
        )?;
        if end > 9_007_199_254_740_991
            || !(1..=3_600_000).contains(&(end - start))
            || self
                .stamps
                .last()
                .is_some_and(|p| p.start + p.length > start)
        {
            return Err(INVALID.into());
        }
        self.stamps.push(Stamp {
            number: self.first.checked_add(i).ok_or(LIMIT)?,
            time,
            start,
            length: end - start,
        });
        Ok(())
    }
}

pub(super) fn timeline(
    nodes: &[Node<'_, '_>],
    period: &Presentation,
    explicit: Option<usize>,
) -> Result<Timeline, String> {
    let mut times = Times {
        scale: integer(attribute(nodes, "timescale").unwrap_or("1"))?,
        offset: integer(attribute(nodes, "presentationTimeOffset").unwrap_or("0"))?,
        first: integer(attribute(nodes, "startNumber").unwrap_or("1"))?,
        stamps: Vec::new(),
    };
    if !(1..=1_000_000_000).contains(&times.scale) {
        return Err(LIMIT.into());
    }
    let offset_ms = scale(times.offset, 1000, times.scale)?;
    if offset_ms > 9_007_199_254_740_991 {
        return Err(LIMIT.into());
    }
    let end = period
        .duration_ms
        .map(|n| scale(n, times.scale, 1000))
        .transpose()?;
    let window = scale(period.window_ms, times.scale, 1000)?;
    let mut timeline = None;
    for node in nodes.iter().rev() {
        if let Some(table) = one(*node, "SegmentTimeline")? {
            timeline = Some(table);
            break;
        }
    }
    if let Some(timeline) = timeline {
        let mut spans = children(timeline, "S").peekable();
        let mut time = times.offset;
        let mut index = 0u64;
        while let Some(span) = spans.next() {
            if let Some(start) = span.attribute("t") {
                time = integer(start)?;
            }
            let d = integer(span.attribute("d").ok_or(INVALID)?)?;
            if d == 0 {
                return Err(INVALID.into());
            }
            let repeat = span.attribute("r").unwrap_or("0");
            let count = if repeat == "-1" {
                if let Some(next) = spans.peek() {
                    let stop = integer(next.attribute("t").ok_or(UNSUPPORTED)?)?;
                    stop.checked_sub(time).ok_or(INVALID)?.div_ceil(d)
                } else if let Some(count) = explicit {
                    (count as u64).checked_sub(index).ok_or(INVALID)?
                } else {
                    let stop = times
                        .offset
                        .checked_add(end.ok_or(UNSUPPORTED)?)
                        .ok_or(LIMIT)?;
                    let ticks = stop.checked_sub(time).ok_or(INVALID)?;
                    if period.live {
                        ticks / d
                    } else {
                        ticks.div_ceil(d)
                    }
                }
            } else {
                integer(repeat)?.checked_add(1).ok_or(LIMIT)?
            };
            if count == 0 {
                return Err(INVALID.into());
            }
            // A live repeat may start years ago. Compute only its active tail.
            let skip = if period.live && explicit.is_none() && repeat == "-1" {
                count.saturating_sub(window.div_ceil(d))
            } else {
                0
            };
            if count - skip > MAX_SEGMENTS as u64 {
                return Err(LIMIT.into());
            }
            time = time
                .checked_add(skip.checked_mul(d).ok_or(LIMIT)?)
                .ok_or(LIMIT)?;
            index = index.checked_add(skip).ok_or(LIMIT)?;
            for _ in skip..count {
                times.push(time, d, index)?;
                time = time.checked_add(d).ok_or(LIMIT)?;
                index = index.checked_add(1).ok_or(LIMIT)?;
            }
        }
    } else {
        let duration = integer(attribute(nodes, "duration").ok_or(UNSUPPORTED)?)?;
        if duration == 0 {
            return Err(INVALID.into());
        }
        let count = match explicit {
            Some(n) => n as u64,
            None if period.live => end.ok_or(UNSUPPORTED)? / duration,
            None => end.ok_or(UNSUPPORTED)?.div_ceil(duration),
        };
        let first = if period.live && explicit.is_none() {
            count.saturating_sub(window.div_ceil(duration))
        } else {
            0
        };
        if count - first > MAX_SEGMENTS as u64 {
            return Err(LIMIT.into());
        }
        for i in first..count {
            let ticks = i.checked_mul(duration).ok_or(LIMIT)?;
            let time = times.offset.checked_add(ticks).ok_or(LIMIT)?;
            let length = if !period.live && explicit.is_none() {
                duration.min(end.ok_or(INVALID)?.checked_sub(ticks).ok_or(INVALID)?)
            } else {
                duration
            };
            times.push(time, length, i)?;
        }
    }
    if times.stamps.is_empty() || explicit.is_some_and(|n| n != times.stamps.len()) {
        return Err(INVALID.into());
    }
    Ok(Timeline {
        offset_ms,
        stamps: times.stamps,
    })
}
