//! Local, reversible presentation of one ordered statistics snapshot.
//! Challenges never grant extra XP. Accessory eligibility follows existing badges.
use super::{
    DayTotals, MIN_SESSION_MS, ReadingAccessory, ReadingChallenge, ReadingInsights, ReadingJourney,
    ReadingMonth, count,
};
use time::OffsetDateTime;

const MONTHS: usize = 6;
const ACCESSORIES: [(&str, &str); 3] = [
    ("spectacles", "first_chapter"),
    ("scarf", "streak_7"),
    ("crown", "books_5"),
];

struct Month {
    first_day: u32,
    elapsed_ms: u64,
    listening_ms: u64,
    summary: ReadingMonth,
}

pub(super) struct Progress {
    week_start: u32,
    threshold_ms: u64,
    weekly: u32,
    monthly: u32,
    best_day: Option<u32>,
    best_ms: u64,
    longest_ms: u32,
    months: Vec<Month>,
}

impl Progress {
    pub(super) fn new(
        today: u32,
        first_visible: u32,
        week_start: u32,
        daily_minutes: u32,
    ) -> Result<Self, String> {
        // Civil dates are already local. Never reinterpret them in the host time zone.
        // Six whole months fit inside the existing 365-day dashboard window.
        let mut through = today;
        let mut months = Vec::with_capacity(MONTHS);
        for _ in 0..MONTHS {
            let date = OffsetDateTime::from_unix_timestamp(i64::from(through) * 86_400)
                .map_err(|_| "Unsupported reading date.".to_owned())?;
            let day_count = u32::from(date.day());
            let first_day = through + 1 - day_count;
            months.push(Month {
                first_day,
                elapsed_ms: 0,
                listening_ms: 0,
                summary: ReadingMonth {
                    first_index: first_day - first_visible,
                    day_count,
                    ..Default::default()
                },
            });
            let Some(previous) = first_day.checked_sub(1) else {
                break;
            };
            through = previous;
        }
        Ok(Self {
            week_start,
            threshold_ms: (u64::from(daily_minutes) * 60_000).max(u64::from(MIN_SESSION_MS)),
            weekly: 0,
            monthly: 0,
            best_day: None,
            best_ms: 0,
            longest_ms: 0,
            months,
        })
    }

    pub(super) fn record(&mut self, row: &DayTotals) {
        // Strict comparison leaves a tie with the first day in the sorted snapshot.
        if row.elapsed_ms > self.best_ms {
            self.best_ms = row.elapsed_ms;
            self.best_day = Some(row.day);
        }
        self.longest_ms = self.longest_ms.max(row.longest_session_ms);
        if self.months.last().is_some_and(|m| row.day < m.first_day) {
            return;
        }
        if row.elapsed_ms >= self.threshold_ms {
            self.weekly += u32::from(row.day >= self.week_start);
            self.monthly += u32::from(row.day >= self.months[0].first_day);
        }
        if let Some(month) = self.months.iter_mut().find(|m| row.day >= m.first_day) {
            month.elapsed_ms += row.elapsed_ms;
            month.listening_ms += row.listening_ms;
            month.summary.active_days += 1;
            month.summary.books += row.books;
            month.summary.chapters += row.chapters;
        }
    }

    pub(super) fn finish(self, insights: &ReadingInsights) -> Result<ReadingJourney, String> {
        let mut months = Vec::with_capacity(self.months.len());
        for mut month in self.months {
            // Truncate only once, just as the dashboard's month total does.
            month.summary.seconds = count(month.elapsed_ms / 1000)?;
            month.summary.listening_seconds = count(month.listening_ms / 1000)?;
            months.push(month.summary);
        }
        let accessories = ACCESSORIES
            .into_iter()
            .map(|(key, badge_id)| ReadingAccessory {
                key: key.into(),
                badge_id: badge_id.into(),
                unlocked: insights
                    .badges
                    .iter()
                    .any(|b| b.id == badge_id && b.unlocked),
            })
            .collect();
        let challenge = |days, target| ReadingChallenge {
            days,
            target,
            achieved: days >= target,
        };
        Ok(ReadingJourney {
            weekly: challenge(self.weekly, 3),
            monthly: challenge(self.monthly, 12),
            best_day: self.best_day,
            best_day_seconds: count(self.best_ms / 1000)?,
            longest_session_seconds: self.longest_ms / 1000,
            months,
            accessories,
        })
    }
}

#[cfg(test)]
mod tests;
