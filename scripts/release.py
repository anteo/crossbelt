import difflib
import fcntl
import json
import os
import plistlib
import re
import subprocess
import xml.etree.ElementTree as ET
from email.utils import formatdate
from pathlib import Path
from urllib.parse import quote


APP_NAME = "Crossbelt"
REPO = "anteo/crossbelt"
GITHUB = f"https://github.com/{REPO}"
RELEASE_BRANCH = "main"
PROJECT = Path("Crossbelt.xcodeproj/project.xcproj")
CHANGELOG = Path("CHANGELOG.md")
APP_INFO = Path(f"build/Build/Products/Release/{APP_NAME}.app/Contents/Info.plist")
ARCHIVE = Path(f"build/{APP_NAME}.zip")
APPCAST = ARCHIVE.with_name("appcast.xml")
SPARKLE_TOOLS = Path("build/SourcePackages/artifacts/sparkle/Sparkle/bin")
# The signing key is stored under its original account in the release Keychain.
SPARKLE_KEY_ACCOUNT = "com.anteo.Filetor"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
VERSION_COMPONENT = r"(?:0|[1-9][0-9]*)"
VERSION = rf"{VERSION_COMPONENT}\.{VERSION_COMPONENT}\.{VERSION_COMPONENT}"
BUMP_LEVELS = ("major", "minor", "patch")


def run(*args, capture=False, input=None):
    return subprocess.run(
        args, check=True, text=True, stdout=subprocess.PIPE if capture else None, input=input
    ).stdout


def output(*args):
    return run(*args, capture=True).strip()


def setting(project, name, pattern):
    values = re.findall(rf'(?m)^[ \t]*"{name}": "({pattern})",$', project)
    if len(values) != 1:
        raise SystemExit(f"Expected one {name} in {PROJECT}.")
    return values[0]


def require_ancestor(base, head, message):
    try:
        run("git", "merge-base", "--is-ancestor", base, head)
    except subprocess.CalledProcessError:
        raise SystemExit(message) from None


def release_notes(changelog, version):
    sections = re.split(r"(?m)^##[ \t]+", changelog)[1:]
    notes = []
    for section in sections:
        heading, _, body = section.partition("\n")
        if heading.strip() == version:
            notes.append(body.strip())
    if len(notes) != 1 or not notes[0]:
        raise SystemExit(f"Expected one non-empty '## {version}' section in CHANGELOG.md.")
    return notes[0] + "\n"


def bump_version(version, level):
    major, minor, patch = map(int, version.split("."))
    if level == "major":
        return f"{major + 1}.0.0"
    if level == "minor":
        return f"{major}.{minor + 1}.0"
    return f"{major}.{minor}.{patch + 1}"


def prepare_version(head, project, changelog, version, build):
    release_notes(changelog, "Unreleased")
    updated_project = re.sub(
        rf'(?m)^([ \t]*"MARKETING_VERSION": "){VERSION}(",)$', rf"\g<1>{version}\2", project
    )
    updated_project = re.sub(
        r'(?m)^([ \t]*"CURRENT_PROJECT_VERSION": ")[1-9][0-9]*(",)$',
        rf"\g<1>{build}\2", updated_project,
    )
    updated_changelog = re.sub(r"(?m)^##[ \t]+Unreleased[ \t]*$", f"## {version}", changelog)
    notes = release_notes(updated_changelog, version)

    changes = ((PROJECT, project, updated_project), (CHANGELOG, changelog, updated_changelog))
    patch = "".join(
        line if line.endswith("\n") else f"{line}\n\\ No newline at end of file\n"
        for path, before, after in changes
        for line in difflib.unified_diff(
            before.splitlines(keepends=True), after.splitlines(keepends=True), f"a/{path}", f"b/{path}"
        )
    )
    ensure_clean()
    if output("git", "rev-parse", "HEAD") != head:
        raise SystemExit(f"{RELEASE_BRANCH} changed while preparing the version. Run make release again.")
    run("git", "apply", "-", input=patch)
    try:
        run("git", "commit", "--only", "-m", f"chore(release): prepare {APP_NAME} {version}", "--",
            str(PROJECT), str(CHANGELOG))
    except (subprocess.CalledProcessError, KeyboardInterrupt):
        if output("git", "rev-parse", "HEAD") == head:
            run("git", "apply", "--reverse", "-", input=patch)
        raise
    return output("git", "rev-parse", "HEAD"), notes


def find_release(tag):
    matches = output(
        "gh", "api", "--paginate", f"repos/{REPO}/releases?per_page=100",
        "--jq", f'.[] | select(.tag_name == "{tag}") | {{draft, html_url}}',
    )
    return json.loads(matches) if matches else None


def ensure_clean():
    if output("git", "branch", "--show-current") != RELEASE_BRANCH:
        raise SystemExit(f"Run make release from the {RELEASE_BRANCH} branch.")
    if output("git", "status", "--porcelain"):
        raise SystemExit(f"Commit changes on {RELEASE_BRANCH} before creating a release.")


def sparkle_public_key():
    try:
        return output(str(SPARKLE_TOOLS / "generate_keys"), "--account", SPARKLE_KEY_ACCOUNT, "-p")
    except FileNotFoundError:
        raise SystemExit(f"Sparkle's signing tools were not found in {SPARKLE_TOOLS}.") from None
    except subprocess.CalledProcessError:
        raise SystemExit(f"The Sparkle signing key for {SPARKLE_KEY_ACCOUNT} is missing or inaccessible.") from None


def write_appcast(info, title, tag, notes):
    sign = (str(SPARKLE_TOOLS / "sign_update"), "--account", SPARKLE_KEY_ACCOUNT)
    signature = output(*sign, "-p", str(ARCHIVE))
    ET.register_namespace("sparkle", SPARKLE_NS)
    root = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = f"{APP_NAME} Updates"
    ET.SubElement(channel, "link").text = f"{GITHUB}/releases"
    ET.SubElement(channel, f"{{{SPARKLE_NS}}}bundleIdentifier").text = info["CFBundleIdentifier"]
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = title
    ET.SubElement(item, "link").text = f"{GITHUB}/releases/tag/{tag}"
    ET.SubElement(item, "pubDate").text = formatdate(usegmt=True)
    ET.SubElement(item, "description", {f"{{{SPARKLE_NS}}}format": "markdown"}).text = notes
    ET.SubElement(item, f"{{{SPARKLE_NS}}}version").text = info["CFBundleVersion"]
    ET.SubElement(item, f"{{{SPARKLE_NS}}}shortVersionString").text = info["CFBundleShortVersionString"]
    if minimum_system_version := info.get("LSMinimumSystemVersion"):
        ET.SubElement(item, f"{{{SPARKLE_NS}}}minimumSystemVersion").text = minimum_system_version
    ET.SubElement(item, "enclosure", {
        "url": f"{GITHUB}/releases/download/{tag}/{quote(ARCHIVE.name)}",
        "length": str(ARCHIVE.stat().st_size),
        "type": "application/octet-stream",
        f"{{{SPARKLE_NS}}}edSignature": signature,
    })
    ET.indent(root)
    ET.ElementTree(root).write(APPCAST, encoding="utf-8", xml_declaration=True)
    run(*sign, str(APPCAST))


def release(requested_version=None):
    if (requested_version is not None and requested_version not in BUMP_LEVELS
            and not re.fullmatch(VERSION, requested_version)):
        raise SystemExit("VERSION must be major, minor, patch, or a version such as 1.2.3.")

    ensure_clean()
    remote = output("git", "remote", "get-url", "--push", "origin").lower().removesuffix(".git")
    if remote not in {f"git@github.com:{REPO}", f"ssh://git@github.com/{REPO}", GITHUB}:
        raise SystemExit(f"origin must push to {GITHUB}.")

    release_ref = f"refs/heads/{RELEASE_BRANCH}"
    remote_ref = f"refs/remotes/origin/{RELEASE_BRANCH}"
    run(
        "git", "fetch", "--no-tags", "origin",
        f"{release_ref}:{remote_ref}", "refs/tags/v*:refs/tags/v*",
    )
    head = output("git", "rev-parse", "HEAD")
    require_ancestor(remote_ref, head, f"origin/{RELEASE_BRANCH} has changes missing from {RELEASE_BRANCH}. Integrate them first.")

    project = run("git", "show", f"{head}:{PROJECT.as_posix()}", capture=True)
    current_version = setting(project, "MARKETING_VERSION", VERSION)
    version = requested_version or current_version
    if version in BUMP_LEVELS:
        version = bump_version(current_version, version)
    version_changed = version != current_version
    if tuple(map(int, version.split("."))) < tuple(map(int, current_version.split("."))):
        raise SystemExit(f"Release version must be {current_version} or newer.")
    build = setting(project, "CURRENT_PROJECT_VERSION", r"[1-9][0-9]*")
    title = f"{APP_NAME} {version}"
    tag = f"v{version}"
    existing_tag = output("git", "tag", "--list", tag)
    if existing_tag and (version_changed or output("git", "rev-parse", f"{tag}^{{commit}}") != head):
        raise SystemExit(f"{tag} already points to another commit. Set the next version before releasing.")

    existing_release = find_release(tag)
    if existing_release:
        if not existing_tag:
            raise SystemExit(f"GitHub has a release for {tag} without a matching tag.")
        if not existing_release["draft"]:
            print(f"Already published: {existing_release['html_url']}")
            return

    changelog = run("git", "show", f"{head}:{CHANGELOG.as_posix()}", capture=True)
    if version_changed:
        build = str(int(build) + 1)
        head, notes = prepare_version(head, project, changelog, version, build)
    else:
        notes = release_notes(changelog, version)
    run("make", "zip", "CONFIGURATION=Release")
    with APP_INFO.open("rb") as info_file:
        info = plistlib.load(info_file)
    if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (version, build):
        raise SystemExit(f"The packaged app does not match {title}.")
    if info["SUPublicEDKey"] != sparkle_public_key():
        raise SystemExit("The Sparkle signing key does not match the public key in the packaged app.")
    write_appcast(info, title, tag, notes)
    ensure_clean()
    if output("git", "rev-parse", "HEAD") != head:
        raise SystemExit(f"{RELEASE_BRANCH} changed during the build. Run make release again.")

    if not existing_tag:
        run("git", "tag", "-a", tag, head, "-m", title)
    run("git", "push", "--atomic", "origin", f"{head}:{release_ref}", f"refs/tags/{tag}")

    if not existing_release:
        run("gh", "release", "create", tag, "--repo", REPO, "--draft", "--verify-tag",
            "--title", title, "--notes-file", "-", input=notes)
    else:
        run("gh", "release", "edit", tag, "--repo", REPO, "--title", title, "--notes-file", "-", input=notes)
    upload_options = ["--clobber"] if existing_release else []
    run("gh", "release", "upload", tag, str(ARCHIVE), str(APPCAST), "--repo", REPO, *upload_options)
    run("gh", "release", "edit", tag, "--repo", REPO, "--draft=false", "--latest")


if __name__ == "__main__":
    lock_path = Path(output("git", "rev-parse", "--git-path", "crossbelt-release.lock"))
    with lock_path.open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit(f"A {APP_NAME} release is already running.")
        try:
            release(os.environ.get("CROSSBELT_RELEASE_VERSION") or None)
        except subprocess.CalledProcessError as error:
            raise SystemExit(error.returncode)
