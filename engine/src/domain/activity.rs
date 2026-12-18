#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Activity {
    pub book_id: u32,
    pub index: u32,
    pub title: String,
    pub time: f64,
    pub available: bool,
    pub was_read: bool,
}
pub trait ActivityRepository {
    fn page(&mut self, history: bool, offset: u32, limit: u32) -> Result<Vec<Activity>, String>;
    fn clear_history(&mut self, id: Option<u32>) -> Result<(), String>;
    fn mark_as_read(&mut self, id: u32, index: u32, value: bool) -> Result<(), String>;
}
pub fn recent_chapters(
    repo: &mut impl ActivityRepository,
    history: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<Activity>, String> {
    if !(1..=250).contains(&limit) {
        return Err("Select between 1 and 250 chapters at a time.".into());
    }
    repo.page(history, offset, limit)
}
