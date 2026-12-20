"""Feature ownership and representative callers. Never derive commands from paths."""
from dataclasses import dataclass, field
from pathlib import PurePosixPath


@dataclass(frozen=True)
class Feature:
    # Cargo test targets and Flutter test subdirectories/files (relative to test/).
    rust: str = ""
    flutter: str = ""
    gates: str = ""


FEATURES = {
    "downloads": Feature("downloads linked migration restore backup", "downloads chapters shelf sources"),
    "library": Feature(
        "activity annotations backup categories category_rules health import linked migration "
        "quotes restore reviews shelf shelf_query statistics library_perf",
        "library chapters shelf notebook downloads activity_test.dart collections_test.dart "
        "shelf_test.dart notebook_route_test.dart",
    ),
    "shelf": Feature("shelf shelf_query categories category_rules downloads linked",
                     "shelf library downloads shelf_test.dart collections_test.dart"),
    "reader": Feature("activity annotations reader_media reading_rules reading_rule_backup "
                      "preferences statistics",
                      "reader chapters preferences speech reader_display_test.dart reader_rules_test.dart"),
    "sources": Feature("wasm_api source_comparison source_cover_preview thumbnail downloads linked migration "
                       "diagnostics", "sources downloads migration storage", "source_host"),
    "migration": Feature("migration linked legacy downloads backup restore",
                         "migration sources downloads chapters"),
    "translation": Feature("translation_service translations reading_rules reading_rule_backup "
                           "backup", "translation reader speech reader_rules_test.dart"),
    "speech": Feature("speech_service speech_profiles reader_media reading_rules",
                      "speech reader platform"),
    "preferences": Feature("feature_preferences preferences reading_rules sync_config",
                           "preferences platform reader storage"),
    "storage": Feature("backup restore legacy migration drive cloud_sync sync_config",
                       "storage platform backup_test.dart onboarding"),
    "backup": Feature("backup restore legacy migration downloads reading_rule_backup "
                      "cloud_sync translations", "backup_test.dart storage migration downloads"),
    "imports": Feature("import epub pdf legacy health reader_media restore",
                       "library chapters more backup_test.dart"),
    "sync": Feature("cloud_sync sync_config drive backup restore",
                    "storage platform translation security"),
    "tracking": Feature("activity preferences statistics", "tracking platform track_route_test.dart"),
    "community": Feature("quotes reviews statistics", "community library notebook"),
    "statistics": Feature("statistics activity", "statistics more community activity_test.dart"),
    "security": Feature("lock preferences feature_preferences",
                        "security platform sources storage"),
    "diagnostics": Feature("diagnostics health linked",
                           "more storage sources library"),
    "more": Feature("diagnostics statistics health epub", "more library statistics"),
    "platform": Feature("lock speech_profiles preferences", "platform security speech storage"),
    "onboarding": Feature("", "onboarding storage widget_test.dart"),
    "design": Feature("", "", "all_flutter"),
    "database": Feature("", "", "all_rust all_flutter contracts"),
    "network": Feature("", "", "all_rust all_flutter contracts"),
    "bridge": Feature("", "", "all_rust all_flutter contracts"),
    "localization": Feature("", "", "all_flutter localization"),
    "web": Feature("", "", "web contracts"),
    "android": Feature("", "platform speech storage", "android"),
    "tooling": Feature("", "", "tools"),
    "playground": Feature("", "playground", "localization"),
    "cli": Feature("", "", "cli"),
}
ALIASES = {"l10n": "localization", "cloud": "sync", "schema": "database",
           "contracts": "bridge", "source": "sources", "download": "downloads"}

# Features with several engine modules, shared tables or independently named tests.
MODULES = {
    "library": "activity annotations categories category_rules quotes quote_export reviews health library_perf",
    "downloads": "linked offline_chapters",
    "shelf": "shelf_query",
    "reader": "reading reading_preferences reader_font reader_fonts reader_media",
    "sources": "source_comparison wasm_sources wasm_api source_cover_preview cover thumbnail",
    "translation": "translation_service translations reading_rules reading_rule_backup",
    "speech": "speech_service speech_profiles waveform",
    "backup": "restore legacy",
    "imports": "import epub pdf local xml_text",
    "sync": "drive sync_config cloud_sync",
    "security": "lock",
    "database": "sqlite sqlite_pool feature_imports preference_imports feature_preferences kv",
    "network": "service_http service_fixture credentials oauth_callback",
}
RUST_OWNER = {name: key for key, names in MODULES.items() for name in names.split()}
TEST_OWNER = {
    "chapters": "library", "notebook": "library", "bridge": "bridge",
    "l10n": "localization", "activity_test.dart": "library",
    "backup_test.dart": "backup", "collections_test.dart": "shelf",
    "notebook_route_test.dart": "library", "reader_display_test.dart": "reader",
    "reader_rules_test.dart": "reader", "shelf_test.dart": "shelf",
    "track_route_test.dart": "tracking", "locale_flow_test.dart": "localization",
}


@dataclass
class Selection:
    features: set[str] = field(default_factory=set)
    rust: set[str] = field(default_factory=set)
    flutter: set[str] = field(default_factory=set)
    gates: set[str] = field(default_factory=set)
    reasons: set[str] = field(default_factory=set)
    fallback: bool = False

    def broaden(self, reason):
        self.fallback = True
        self.reasons.add(reason)
        self.gates.update(("all_rust", "all_flutter", "contracts", "tools", "web", "localization"))

    def add(self, name, side="both"):
        owner = FEATURES.get(name)
        if owner is None:
            self.broaden("Unknown ownership requires broad application and tooling checks.")
            return
        self.features.add(name)
        self.gates.update(owner.gates.split())
        if side != "flutter":
            self.rust.update(owner.rust.split())
        if side != "rust":
            self.flutter.update(owner.flutter.split())

    def changed(self, path: str):
        """Classify both old and new names, including paths no longer on disk."""
        parts = PurePosixPath(path).parts
        if path.startswith("docs/") or path.endswith(".md"):
            self.reasons.add("Documentation changes have no executable test targets.")
        elif path.startswith(("tool/l10n/", "app/lib/l10n/", "app/assets/l10n/")):
            self.add("localization")
        elif path.startswith(("app/playground/", "app/test/playground/")):
            self.add("playground", "flutter")
        elif path in ("tool/playground.py", "tool/test_playground.py"):
            self.add("tooling")
            self.add("playground", "flutter")
        elif path == "app/lib/features/sources/presentation/installed_source_tile.dart":
            self.add("sources", "flutter")
            self.add("playground", "flutter")
        elif path.startswith(("tool/gen_http_models", "tool/test_gen_http_models")):
            self.add("bridge")
            self.add("tooling")
        elif path.startswith((".github/workflows/", "tool/dev.", "tool/test_lan.")):
            self.add("tooling")
            self.gates.update(("all_rust", "all_flutter", "web", "contracts", "localization"))
            self.reasons.add("Build or CI changes affect the full development workflow.")
        elif (path.startswith(("tool/verification/", "tool/test_verification.", "tool/architecture"))
              or path in {"tool/integration_candidate.py", "tool/integration_queue.py",
                          "tool/test_integration_queue.py", "tool/dev_metrics.py",
                          "tool/test_dev_metrics.py", "tool/test_ledger.py", "tool/test_parallel.py",
                          "tool/test_evidence.py", "tool/test_cargo_failures.py",
                          "tool/test_flutter_failures.py", "tool/owned_files.py", "tool/workspaces.py",
                          "tool/test_workspaces.py"}):
            self.add("tooling")
        elif path.startswith(("app/android/", "tool/android-", "tool/check-android", "tool/install-android")):
            self.add("android")
        elif path.startswith(("app/windows/", "app/integration_test/")):
            self.gates.add("native")
            self.add("bridge")
        elif path.startswith("app/web/"):
            self.add("web")
        elif path.startswith(("app/lib/bridge/", "app/hook/", "app/flutter_rust_bridge.",
                              "engine/src/api", "engine/src/frb_generated", "flutter_rust_bridge.")):
            self.add("bridge")
        elif path.startswith("engine/") and path.endswith(("Cargo.toml", "Cargo.lock", ".sql")):
            self.add("database")
        elif path.startswith(("engine/source_host/", "engine/source_sdk/", "engine/source_examples/")):
            self.add("sources")
            self.gates.update(("all_rust", "contracts"))
        elif path.startswith(("engine/source_cli/", "engine/cli/")):
            self.add("cli")
        elif path.startswith("engine/server/"):
            self.add("web")
        elif path.startswith(("engine/src/domain/mod.", "engine/src/data/mod.", "engine/src/lib.",
                              "engine/tests/support/", "engine/.cargo/", ".cargo/")):
            self.add("database")
        elif path.startswith(("engine/src/domain/", "engine/src/data/", "engine/tests/")):
            index = 2 if parts[1] == "tests" else 3
            module = parts[index].split(".")[0]
            self.add(RUST_OWNER.get(module, module), "rust")
            if parts[1] == "tests" and module not in self.rust and "all_rust" not in self.gates:
                self.broaden("An integration test has no registered Cargo target.")
        elif path.startswith(("app/lib/features/library/domain/library.dart", "app/lib/design/",
                              "app/lib/shared/", "app/lib/platform/", "app/lib/app",
                              "app/lib/main.", "app/lib/settings.", "app/lib/preview",
                              "app/assets/", "app/packages/", "app/pubspec.", "app/analysis_options.",
                              "app/test/support/", "app/test/flutter_test_config.", "app/test/architecture_",
                              "app/test/widget_test.")):
            self.gates.add("all_flutter")
            self.reasons.add("Shared Flutter code, assets or dependencies require all widget suites.")
        elif path.startswith("app/lib/features/"):
            owner = parts[3]
            if owner == "library" and any(part.startswith("shelf") for part in parts[4:]):
                owner = "shelf"
            self.add(owner, "flutter")
        elif path.startswith("app/test/"):
            self.add(TEST_OWNER.get(parts[2], parts[2]), "flutter")
        else:
            self.broaden("Unknown ownership requires broad application and tooling checks.")
