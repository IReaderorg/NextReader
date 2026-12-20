"""Static evidence from owned application sources, independent of generated output."""
from collections import Counter
from dataclasses import dataclass, field

API = "engine/src/api.rs"
RPC = "engine/server/src/rpc.rs"
TERMINAL = "engine/server/src/rpc/terminal.rs"
DART = "app/lib/bridge/http/http_api.dart"
GENERATOR = "tool/gen_http_models.py"
BRIDGE = "app/flutter_rust_bridge.yaml"
ENGINE = "engine/Cargo.toml"
APP = "app/pubspec.yaml"
STAMP = "tool/contract_inputs.json"
MESSAGES = "engine/cli/src/messages.rs"


@dataclass
class Findings:
    """Bound serialized diagnostics. Keep totals even when examples are capped."""
    issues: list = field(default_factory=list)
    changes: list = field(default_factory=list)
    counts: Counter = field(default_factory=lambda: Counter(errors=0, warnings=0, changes=0))

    def issue(self, code, path, message, line=1, *, warning=False):
        self.counts["warnings" if warning else "errors"] += 1
        if len(self.issues) < 128:
            self.issues.append({"code": "contracts." + code, "path": path, "line": line,
                                "severity": "warning" if warning else "error", "message": message})

    def change(self, kind, name, path, *, breaking=False):
        self.counts["changes"] += 1
        if len(self.changes) < 256:
            self.changes.append({"kind": kind, "name": name, "breaking": breaking})
        if breaking:
            self.issue("breaking", path, f"Preserve {name} or add a versioned replacement.")
