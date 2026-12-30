"""Generate clean GitHub release notes from GitHub Releases/Compare APIs and dist/ assets."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]

_SKIP_SUBJECT = re.compile(
    r"^(?:"
    r"merge (?:pull request|branch|remote-tracking branch)\b|"
    r"bump (?:app )?version\b|"
    r"release v?\d+\.\d+\.\d+\b|"
    r"checkpoint\b|"
    r"wip\b"
    r")",
    re.IGNORECASE,
)

_CONVENTIONAL = re.compile(
    r"^(?P<kind>feat|fix|perf|docs|refactor|ci|build|chore|style|test)"
    r"(?:\((?P<scope>[^)]+)\))?(?P<breaking>!)?:\s*(?P<text>.+)$",
    re.IGNORECASE,
)

_PR_REF = re.compile(r"(?:#|/pull/)(\d+)\b")

_CATEGORY_ORDER = (
    ("features", "✨ What's New"),
    ("fixes", "🐛 Fixes & Improvements"),
    ("perf", "⚡ Performance & Build"),
    ("docs", "📚 Documentation & Other"),
)


def _gh_api(endpoint, *, method="GET", fields=None):
    cmd = ["gh", "api", endpoint]
    if method != "GET":
        cmd.extend(["--method", method])
    for key, value in (fields or {}).items():
        if value is not None:
            cmd.extend(["-f", f"{key}={value}"])
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        return None
    try:
        return json.loads(proc.stdout)
    except json.JSONDecodeError:
        return None


def find_previous_tag(releases, current_tag):
    """Return the newest non-draft release tag different from current_tag."""
    if not isinstance(releases, list):
        return None
    current_prerelease = "-" in current_tag
    fallback = None
    for item in releases:
        if not isinstance(item, dict) or item.get("draft"):
            continue
        tag = item.get("tag_name")
        if not tag or tag == current_tag:
            continue
        if not current_prerelease and item.get("prerelease"):
            if fallback is None:
                fallback = tag
            continue
        return tag
    return fallback


def _normalize(text):
    text = _PR_REF.sub("", text.lower())
    return re.sub(r"[^a-z0-9]+", " ", text).strip()


def _format_subject(subject):
    subject = subject.strip().rstrip(".")
    match = _CONVENTIONAL.match(subject)
    if match:
        scope = (match.group("scope") or "").strip()
        body = match.group("text").strip()
        if body:
            body = body[0].upper() + body[1:]
        if scope:
            label = scope[0].upper() + scope[1:]
            return f"**{label}:** {body}"
        return body
    if subject:
        return subject[0].upper() + subject[1:]
    return subject


def classify_commit(subject):
    """Classify a commit subject into features, fixes, perf, or docs."""
    lower = subject.strip().lower()
    match = _CONVENTIONAL.match(subject.strip())
    if match:
        kind = match.group("kind").lower()
        if kind == "feat":
            return "features"
        if kind in {"fix", "refactor", "style"}:
            return "fixes"
        if kind in {"perf", "ci", "build"}:
            return "perf"
        return "docs"
    if any(
        token in lower
        for token in ("readme", "release notes", "docs", "documentation", "changelog")
    ):
        return "docs"
    if any(
        token in lower
        for token in (
            "speed up",
            "build cache",
            "cache",
            "workflow",
            "github actions",
            "ci ",
            " ci",
            "benchmark",
            "sccache",
        )
    ):
        return "perf"
    if any(
        lower.startswith(prefix)
        for prefix in (
            "add ",
            "implement ",
            "support ",
            "redesign ",
            "make ",
            "give ",
            "create ",
            "enable ",
            "introduce ",
        )
    ):
        return "features"
    if any(
        lower.startswith(prefix)
        for prefix in (
            "fix ",
            "upgrade ",
            "handle ",
            "prevent ",
            "resolve ",
            "repair ",
            "improve ",
            "tighten ",
            "compact ",
            "fallback ",
            "preserve ",
        )
    ):
        return "fixes"
    return "fixes"


def _extract_pr_notes_sections(generated_body):
    """Strip the trailing Full Changelog line from GitHub's generated PR notes."""
    if not generated_body:
        return "", set(), set()
    lines = generated_body.strip().splitlines()
    kept = []
    pr_numbers = set()
    normalized_lines = set()
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("**Full Changelog**:") or stripped.startswith("Full Changelog:"):
            continue
        if stripped.startswith("* ") or stripped.startswith("- "):
            for match in _PR_REF.finditer(stripped):
                pr_numbers.add(match.group(1))
            normalized_lines.add(_normalize(stripped))
        kept.append(line)
    # Drop orphan "## What's Changed" heading if no PR bullets exist.
    has_bullets = any(line.lstrip().startswith(("* ", "- ")) for line in kept)
    if not has_bullets:
        return "", set(), set()
    return "\n".join(kept).strip(), pr_numbers, normalized_lines


def categorize_commits(commits, repo, *, covered_prs=None, covered_lines=None):
    """Filter, deduplicate, and group direct commits into clean Markdown sections."""
    covered_prs = covered_prs or set()
    covered_lines = covered_lines or set()
    buckets = {key: [] for key, _ in _CATEGORY_ORDER}
    seen = set()
    for entry in commits or []:
        if not isinstance(entry, dict):
            continue
        sha = str(entry.get("sha") or "").strip()
        commit_obj = entry.get("commit") if isinstance(entry.get("commit"), dict) else {}
        message = str(commit_obj.get("message") or entry.get("message") or "")
        subject = message.splitlines()[0].strip() if message else ""
        if not subject or _SKIP_SUBJECT.match(subject):
            continue
        pr_refs = set(_PR_REF.findall(subject))
        if pr_refs and (pr_refs & covered_prs):
            continue
        norm = _normalize(subject)
        if not norm or norm in seen or any(norm in line for line in covered_lines):
            continue
        seen.add(norm)
        category = classify_commit(subject)
        formatted = _format_subject(subject)
        if sha:
            short = sha[:7]
            formatted = f"{formatted} ([`{short}`](https://github.com/{repo}/commit/{sha}))"
        buckets[category].append(f"- {formatted}")
    sections = []
    for key, title in _CATEGORY_ORDER:
        if buckets[key]:
            sections.append(f"### {title}\n\n" + "\n".join(buckets[key]))
    return "\n\n".join(sections)


def _human_size(num_bytes):
    if num_bytes >= 1024 * 1024:
        return f"{num_bytes / (1024 * 1024):.1f} MB"
    if num_bytes >= 1024:
        return f"{num_bytes / 1024:.0f} KB"
    return f"{num_bytes} B"


def build_downloads_section(dist_dir, tag, repo):
    """Build a clean Downloads & Verification section from files in dist/."""
    if not dist_dir or not dist_dir.is_dir():
        return ""
    files = sorted(p for p in dist_dir.iterdir() if p.is_file())
    if not files:
        return ""

    base_url = f"https://github.com/{repo}/releases/download/{tag}"
    app_rows = []
    cli_rows = []
    verify_files = []

    def row(platform, path, note):
        size = _human_size(path.stat().st_size)
        return f"| {platform} | [`{path.name}`]({base_url}/{path.name}) | {size} | {note} |"

    for path in files:
        name = path.name
        if name.endswith(".sig") or name == "SHA256SUMS":
            verify_files.append(name)
        elif name.endswith("-android-arm64.apk"):
            app_rows.append(row("Android (ARM64)", path, "**Recommended** for most modern phones"))
        elif name.endswith("-android-armeabi-v7a.apk"):
            app_rows.append(row("Android (ARMv7)", path, "Older 32-bit Android devices"))
        elif name.endswith("-android-x86_64.apk"):
            app_rows.append(row("Android (x86_64)", path, "Emulators, Chromebooks, Intel tablets"))
        elif name.endswith("-windows-x64.zip"):
            app_rows.append(row("Windows (x64)", path, "Portable zip — unzip and run `omnira.exe`"))
        elif name.startswith("omnira-cli-") and name.endswith(".zip"):
            if "windows" in name:
                cli_rows.append(row("CLI — Windows (x64)", path, "Headless engine & source CLI"))
            elif "linux" in name:
                cli_rows.append(row("CLI — Linux (x64)", path, "Headless engine & source CLI"))
            elif "darwin" in name:
                cli_rows.append(row("CLI — macOS", path, "Headless engine & source CLI"))
            else:
                cli_rows.append(row("CLI", path, "Headless engine & source CLI"))

    parts = []
    if app_rows:
        parts.append(
            "## Downloads\n\n"
            "| Platform | File | Size | Notes |\n"
            "| --- | --- | ---: | --- |\n"
            + "\n".join(app_rows)
        )

    extras = []
    if cli_rows:
        extras.append(
            "| Target | File | Size | Notes |\n"
            "| --- | --- | ---: | --- |\n"
            + "\n".join(cli_rows)
        )
    if "SHA256SUMS" in verify_files:
        extras.append(
            "All release files include `SHA256SUMS`, Ed25519 `.sig` detached signatures, "
            "and GitHub Sigstore build attestations:\n\n"
            "```bash\n"
            "sha256sum --check SHA256SUMS\n"
            f"gh attestation verify <file> --repo {repo}\n"
            "```"
        )
    if extras:
        parts.append(
            "<details>\n"
            "<summary>CLI downloads &amp; signature verification</summary>\n\n"
            + "\n\n".join(extras)
            + "\n\n</details>"
        )
    return "\n\n".join(parts)


def compose_release_notes(
    *,
    tag,
    repo,
    previous_tag=None,
    generated_pr_body="",
    commits=None,
    dist_dir=None,
    custom_notes_path=None,
):
    """Compose complete, tidy Markdown release notes."""
    downloads = build_downloads_section(dist_dir, tag, repo)

    if custom_notes_path and custom_notes_path.is_file():
        custom = custom_notes_path.read_text(encoding="utf-8").strip()
        blocks = [custom]
        if downloads and "## Downloads" not in custom and "## Download" not in custom:
            blocks.append(downloads)
        if previous_tag and "Full Changelog" not in custom:
            blocks.append(
                f"**Full Changelog:** "
                f"[`{previous_tag}...{tag}`](https://github.com/{repo}/compare/{previous_tag}...{tag})"
            )
        return "\n\n".join(blocks).strip() + "\n"

    pr_notes, covered_prs, covered_lines = _extract_pr_notes_sections(generated_pr_body)
    commit_notes = categorize_commits(
        commits,
        repo,
        covered_prs=covered_prs,
        covered_lines=covered_lines,
    )

    blocks = [f"## Omnira {tag}"]
    if previous_tag:
        blocks.append(f"Changes since `{previous_tag}`.")
    if pr_notes:
        blocks.append(pr_notes)
    if commit_notes:
        blocks.append(commit_notes)
    if not pr_notes and not commit_notes:
        blocks.append("Maintenance and stability improvements.")
    if downloads:
        blocks.append(downloads)
    if previous_tag:
        blocks.append(
            f"**Full Changelog:** "
            f"[`{previous_tag}...{tag}`](https://github.com/{repo}/compare/{previous_tag}...{tag})"
        )
    return "\n\n".join(blocks).strip() + "\n"


def generate_from_github(tag, repo, dist_dir=None, custom_notes_dir=None):
    """Query GitHub APIs via gh CLI and compose release notes with safe fallbacks."""
    releases = _gh_api(f"repos/{repo}/releases?per_page=30")
    previous_tag = find_previous_tag(releases, tag)

    gen_fields = {"tag_name": tag}
    if previous_tag:
        gen_fields["previous_tag_name"] = previous_tag
    generated = _gh_api(
        f"repos/{repo}/releases/generate-notes",
        method="POST",
        fields=gen_fields,
    )
    generated_body = generated.get("body", "") if isinstance(generated, dict) else ""

    commits = []
    if previous_tag:
        compared = _gh_api(f"repos/{repo}/compare/{previous_tag}...{tag}")
        if isinstance(compared, dict) and isinstance(compared.get("commits"), list):
            commits = compared["commits"]

    custom_path = None
    if custom_notes_dir:
        candidate = Path(custom_notes_dir) / f"{tag}.md"
        if candidate.is_file():
            custom_path = candidate

    return compose_release_notes(
        tag=tag,
        repo=repo,
        previous_tag=previous_tag,
        generated_pr_body=generated_body,
        commits=commits,
        dist_dir=dist_dir,
        custom_notes_path=custom_path,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True, help="Release tag (e.g. v1.0.1)")
    parser.add_argument("--repo", required=True, help="GitHub owner/repo")
    parser.add_argument("--dist", type=Path, help="Directory with signed release assets")
    parser.add_argument(
        "--custom-dir",
        type=Path,
        default=ROOT / "docs" / "releases",
        help="Optional directory with hand-written <tag>.md notes",
    )
    parser.add_argument("--out", type=Path, help="Output Markdown path (defaults to stdout)")
    args = parser.parse_args()

    notes = generate_from_github(
        args.tag,
        args.repo,
        dist_dir=args.dist,
        custom_notes_dir=args.custom_dir,
    )
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(notes, encoding="utf-8", newline="\n")
    else:
        sys.stdout.write(notes)


if __name__ == "__main__":
    main()
