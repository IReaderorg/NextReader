use super::{LocalSettings, Profile, STORAGE, State, SyncProject, Write, input};
use rusqlite::{Connection, params};

impl State {
    pub(super) fn read(conn: &Connection) -> Result<Self, String> {
        let mut state = conn.query_row(
            "SELECT revision,defaults_applied,requires_review,community_proxy_url,plugin_repo_url,
             auto_backup_enabled,backup_interval_hours,max_local_backups,include_covers,wifi_sync_enabled,wifi_sync_port
             FROM sync_configuration WHERE singleton=1
             AND octet_length(community_proxy_url)<=4096 AND octet_length(plugin_repo_url)<=4096",
            [],
            |row| Ok(State {
                revision: row.get(0)?,
                defaults_applied: row.get(1)?,
                requires_review: row.get(2)?,
                profile: Profile {
                    proxy: row.get(3)?,
                    plugin: row.get(4)?,
                    ..Default::default()
                },
                local: LocalSettings {
                    auto_backup_enabled: row.get(5)?,
                    backup_interval_hours: row.get(6)?,
                    max_local_backups: row.get(7)?,
                    include_covers: row.get(8)?,
                    wifi_sync_enabled: row.get(9)?,
                    wifi_sync_port: row.get(10)?,
                },
            }),
        ).map_err(|_| STORAGE)?;
        state.local.validate().map_err(|_| STORAGE)?;
        input::link(&state.profile.proxy).map_err(|_| STORAGE)?;
        input::link(&state.profile.plugin).map_err(|_| STORAGE)?;
        let mut select = conn
            .prepare_cached(
                "SELECT CASE WHEN octet_length(role)<=32 THEN role END,
             CASE WHEN octet_length(url)<=2048 THEN url END,
             CASE WHEN octet_length(anon_key)<=16384 THEN anon_key END FROM sync_projects LIMIT 9",
            )
            .map_err(|_| STORAGE)?;
        let mut rows = select.query([]).map_err(|_| STORAGE)?;
        while let Some(row) = rows.next().map_err(|_| STORAGE)? {
            let field = |index: usize| {
                row.get_ref(index)
                    .map_err(|_| STORAGE)?
                    .as_str()
                    .map_err(|_| STORAGE)
            };
            let name = field(0)?;
            let role = SyncProject::ALL
                .into_iter()
                .find(|role| role.key() == name)
                .ok_or(STORAGE)?;
            let project = input::pair(role, field(1)?, field(2)?).map_err(|_| STORAGE)?;
            if state.profile.projects.insert(role, project).is_some() {
                return Err(STORAGE.into());
            }
        }
        Ok(state)
    }

    /// The caller holds the schema upgrade or an IMMEDIATE transaction.
    pub(super) fn write(&mut self, conn: &Connection, scope: Write) -> Result<(), String> {
        let local = &self.local;
        let written = conn.execute(
            "UPDATE sync_configuration SET revision=revision+1,defaults_applied=?1,
             requires_review=?2,community_proxy_url=?3,plugin_repo_url=?4,
             auto_backup_enabled=?5,backup_interval_hours=?6,max_local_backups=?7,
             include_covers=?8,wifi_sync_enabled=?9,wifi_sync_port=?10 WHERE singleton=1 AND revision=?11",
            params![
                self.defaults_applied,
                self.requires_review,
                self.profile.proxy,
                self.profile.plugin,
                local.auto_backup_enabled,
                local.backup_interval_hours,
                local.max_local_backups,
                local.include_covers,
                local.wifi_sync_enabled,
                local.wifi_sync_port,
                self.revision,
            ],
        ).map_err(|_| STORAGE)?;
        if written != 1 {
            return Err(STORAGE.into());
        }
        self.revision += 1;
        if matches!(scope, Write::Local) {
            return Ok(());
        }
        conn.execute("DELETE FROM sync_projects", [])
            .map_err(|_| STORAGE)?;
        let mut insert = conn
            .prepare_cached("INSERT INTO sync_projects(role,url,anon_key) VALUES(?1,?2,?3)")
            .map_err(|_| STORAGE)?;
        for row in self.profile.projects.values() {
            insert
                .execute(params![row.project.key(), row.url, row.anon_key])
                .map_err(|_| STORAGE)?;
        }
        Ok(())
    }
}
