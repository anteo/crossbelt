import fcntl
import json
import plistlib
import re
import subprocess
from pathlib import Path


APP_NAME = "Filetor+"
REPO = "anteo/filetor-plus"
GITHUB = f"https://github.com/{REPO}"
PROJECT = Path("Filetor.xcodeproj/project.xcproj")
APP_INFO = Path(f"build/Build/Products/Release/{APP_NAME}.app/Contents/Info.plist")
ARCHIVE = Path(f"build/{APP_NAME}.zip")
BUILD_SETTING = re.compile(r'(?m)^([ \t]*"CURRENT_PROJECT_VERSION": ")[0-9]+(",)$')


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


def release_notes(source, version, tag):
    pattern = "v[0-9]*.[0-9]*.[0-9]*+[0-9]*"
    if output("git", "tag", "--merged", source, "--list", pattern):
        previous = output("git", "describe", "--tags", "--abbrev=0", "--match", pattern, source)
    else:
        previous = f"v{version}"
        if not output("git", "tag", "--list", previous):
            ref = f"refs/tags/{previous}"
            run("git", "fetch", "--no-tags", "https://github.com/davidpraznik/Filetor.git", f"{ref}:{ref}")

    base = output("git", "rev-parse", f"{previous}^{{commit}}")
    require_ancestor(base, source, f"{previous} is not an ancestor of the release source.")
    commits = output("git", "log", "--no-merges", "--format=%H%x09%s", f"{base}..{source}")
    changes = [
        f"- [`{sha[:7]}`]({GITHUB}/commit/{sha}) {subject}"
        for sha, _, subject in (line.partition("\t") for line in commits.splitlines())
    ]
    return "\n".join(["## Changes", "", *changes, "", f"[Full changelog]({GITHUB}/compare/{base}...{tag})", ""])


def find_release(tag):
    matches = output(
        "gh", "api", "--paginate", f"repos/{REPO}/releases?per_page=100",
        "--jq", f'.[] | select(.tag_name == "{tag}") | {{draft, html_url}}',
    )
    return json.loads(matches) if matches else None


def ensure_clean():
    if output("git", "branch", "--show-current") != "local":
        raise SystemExit("Run make release from the local branch.")
    if output("git", "status", "--porcelain"):
        raise SystemExit("Commit changes on local before creating a release.")


def release():
    ensure_clean()
    remote = output("git", "remote", "get-url", "--push", "origin").lower().removesuffix(".git")
    if remote not in {f"git@github.com:{REPO}", f"ssh://git@github.com/{REPO}", GITHUB}:
        raise SystemExit(f"origin must push to {GITHUB}.")

    run(
        "git", "fetch", "--no-tags", "origin",
        "refs/heads/local:refs/remotes/origin/local", "refs/tags/v*:refs/tags/v*",
    )
    head = output("git", "rev-parse", "HEAD")
    require_ancestor("origin/local", head, "origin/local has changes missing from local. Integrate them first.")

    project = PROJECT.read_text(encoding="utf-8")
    version = setting(project, "MARKETING_VERSION", r"[0-9]+\.[0-9]+\.[0-9]+")
    previous_build = int(setting(project, "CURRENT_PROJECT_VERSION", r"[0-9]+"))
    subject = output("git", "log", "-1", "--format=%s", head)
    resuming = subject == f"chore(release): prepare {APP_NAME} {version}+{previous_build}"
    tag_prefix = f"v{version}+"
    used_builds = output("git", "tag", "--list", f"{tag_prefix}*").splitlines()
    used_numbers = [int(tag[len(tag_prefix):]) for tag in used_builds if tag[len(tag_prefix):].isdigit()]
    build = previous_build if resuming else max([previous_build, *used_numbers]) + 1
    release_version = f"{version}+{build}"
    title = f"{APP_NAME} {release_version}"
    tag = f"v{release_version}"
    existing_tag = output("git", "tag", "--list", tag)
    if existing_tag and (not resuming or output("git", "rev-parse", f"{tag}^{{commit}}") != head):
        raise SystemExit(f"{tag} already points to another release. Update local before retrying.")

    existing_release = find_release(tag)
    if existing_release:
        if not resuming:
            raise SystemExit(f"{tag} already has a GitHub release.")
        if not existing_release["draft"]:
            print(f"Already published: {existing_release['html_url']}")
            return

    source = output("git", "rev-parse", f"{head}^") if resuming else head
    notes = release_notes(source, version, tag)
    run("make", "zip", "CONFIGURATION=Release", f"BUILD_NUMBER={build}")
    with APP_INFO.open("rb") as info_file:
        info = plistlib.load(info_file)
    if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (version, str(build)):
        raise SystemExit(f"The packaged app does not match {title}.")
    ensure_clean()
    if output("git", "rev-parse", "HEAD") != head:
        raise SystemExit("local changed during the build. Run make release again.")

    if not resuming:
        updated = BUILD_SETTING.sub(rf"\g<1>{build}\2", project)
        PROJECT.write_text(updated, encoding="utf-8")
        try:
            run("git", "commit", "--only", "-m", f"chore(release): prepare {title}", "--", str(PROJECT))
        except (subprocess.CalledProcessError, KeyboardInterrupt):
            if output("git", "rev-parse", "HEAD") == head and PROJECT.read_text(encoding="utf-8") == updated:
                PROJECT.write_text(project, encoding="utf-8")
            raise
        head = output("git", "rev-parse", "HEAD")

    if not existing_tag:
        run("git", "tag", "-a", tag, head, "-m", release_version)
    run("git", "push", "--atomic", "origin", f"{head}:refs/heads/local", f"refs/tags/{tag}")

    if not existing_release:
        run("gh", "release", "create", tag, "--repo", REPO, "--draft", "--verify-tag",
            "--title", title, "--notes-file", "-", input=notes)
    upload_options = ["--clobber"] if existing_release else []
    run("gh", "release", "upload", tag, str(ARCHIVE), "--repo", REPO, *upload_options)
    run("gh", "release", "edit", tag, "--repo", REPO, "--draft=false", "--latest")


if __name__ == "__main__":
    lock_path = Path(output("git", "rev-parse", "--git-path", "filetor-release.lock"))
    with lock_path.open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit(f"A {APP_NAME} release is already running.")
        try:
            release()
        except subprocess.CalledProcessError as error:
            raise SystemExit(error.returncode)
