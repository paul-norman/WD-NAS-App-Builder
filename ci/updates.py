"""
The daily update check (see README.md, Updates): compares each app with its
upstream releases (ci/updates.conf) and brings one up to date:

    python3 ci/updates.py check [--json] [<target> ...]
    python3 ci/updates.py apply <app> <version>
    python3 ci/updates.py apply recipe:<id> [review]
    python3 ci/updates.py run [--limit <n>]
    python3 ci/updates.py merge [<branch>]

check: each target's current version, the newest upstream one it may move
to, and what an update to it would be - patch, minor or major, its release
date, whether its notes mention a security fix, whether it may be merged by
itself (see policy()). Prints a table, or JSON with --json (for the
workflow).

Targets are the apps, and the recipes (recipe:<id>), whose images each have
their own line in updates.conf (recipe:<id>/<image>). A recipe has up to two
updates: one with every image's newest patch or minor release (and rebuilt
images), and one for review with its major versions and its images marked
manual=yes (apply takes "review" instead of a version for it; see
check_recipe()).

apply: makes the update in the working tree - the version in the app's
apkg.rc (its packaging revision dropped: a new upstream version starts
again) and its static build, the other values its line sets, a new SHA256
for every download whose address uses a value that changed (downloaded and
hashed - the static builds check them), the old version in the app's test
suite, and its lock file removed (its static build writes it again: the
workflow runs it). Prints what it changed, and "lock" if a static build is
needed.

run: the workflow's work - a pull request per update, auto-merge where the
policy allows, stale update pull requests closed (see run()).

merge: only the merging - each open update pull request (or the one on
<branch>, e.g. update/grafana) merged if the policy allows it and CI has
passed (see merge()): run when CI finishes on one, and every few hours.

Network access: GitHub through gh (GH_TOKEN), the rest over HTTPS.
"""

import argparse
import datetime
import hashlib
import json
import pathlib
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

REPO = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "ci"))

import plan  # noqa: E402

CONF = REPO / "ci" / "updates.conf"
USER_AGENT = "wd-nas-app-builder-updates/1.0"
# A new release whose download isn't published yet (a 404 - e.g. a tag made
# before the release files) is tried again for this many hours before it's a
# problem
UNPUBLISHED_HOURS = 7 * 24
# An update merges by itself only once its release is this many hours old
# (unless it's a security fix): time for upstream to withdraw a bad one
WAIT_HOURS = 24
# A recipe's images are often rebuilt under the same tag (newer system
# packages): the new builds come with its other updates, or on their own once
# its last version is this many days old
REBUILD_DAYS = 30
# The images' registries: where their API is, when it isn't at their own name
# (LinuxServer.io's lscr.io only redirects to GitHub's)
REGISTRIES = {
    "docker.io": "registry-1.docker.io",
    "lscr.io": "ghcr.io",
}
MANIFESTS = ", ".join((
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.v2+json",
))
SECURITY = re.compile(r"\bCVE-\d{4}-\d+|\bGHSA-|\bsecurity\b", re.IGNORECASE)
PRERELEASE = re.compile(r"(alpha|beta|rc|dev|pre|preview|nightly|canary)",
                        re.IGNORECASE)


def load_conf():
    """
    The update check's settings: one line per target (an app), with its
    feed, its source and its options (key=value).

    :return: The targets by name: {"feed", "source", "options"}
    """
    targets = {}

    for line in CONF.read_text().splitlines():
        line = line.strip()

        if not line or line.startswith("#"):
            continue

        name, feed, source, *rest = line.split()
        options = {}

        for item in rest:
            key, _, value = item.partition("=")
            options[key] = value

        targets[name] = {"feed": feed, "source": source, "options": options}

    return targets


def http_json(url):
    """
    Fetches a JSON document over HTTPS.

    :param str url: Its address

    :return: The document
    """
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})

    with urllib.request.urlopen(request, timeout=60) as response:
        return json.loads(response.read().decode("utf-8"))


def gh_json(path):
    """
    Fetches one of GitHub's API documents with gh (authenticated: more
    requests allowed).

    :param str path: Its path (e.g. repos/owner/repo/releases)

    :return: The document
    """
    output = subprocess.run(
        ["gh", "api", path], check=True, capture_output=True, text=True
    ).stdout

    return json.loads(output)


def image_name(image):
    """
    Where an image is, from its name in a compose file.

    :param str image: The image, without its tag (e.g. pihole/pihole)

    :return: (its registry's API host, its repository there)
    """
    host, _, repository = image.partition("/")

    if "." not in host:
        host, repository = "docker.io", image

        if "/" not in image:
            repository = f"library/{image}"

    return REGISTRIES.get(host, host), repository


def registry(image, path, method="GET"):
    """
    Asks an image's registry something, with the anonymous token public
    images need.

    :param str image:  The image, without its tag
    :param str path:   What's asked (e.g. manifests/1.0), or a path from the
                       registry's root (a list's next page)
    :param str method: GET or HEAD

    :return: (the reply's headers, its body)
    """
    host, repository = image_name(image)
    address = f"https://{host}"
    address += path if path.startswith("/") else f"/v2/{repository}/{path}"
    headers = {"User-Agent": USER_AGENT, "Accept": MANIFESTS}

    for attempt in (1, 2):
        request = urllib.request.Request(
            address, headers=headers, method=method
        )

        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return response.headers, response.read()
        except urllib.error.HTTPError as error:
            if error.code != 401 or attempt == 2:
                raise

            asked = dict(re.findall(
                r'(\w+)="([^"]*)"', error.headers["WWW-Authenticate"]
            ))

        token = http_json(
            f"{asked['realm']}?service={asked['service']}"
            f"&scope=repository:{repository}:pull"
        )
        headers["Authorization"] = f"Bearer {token['token']}"


def image_digest(image, tag):
    """
    The digest an image's tag is at now.

    :param str image: The image, without its tag
    :param str tag:   The tag

    :return: The digest (sha256:...), or None if there's no such tag
    """
    try:
        headers, _ = registry(image, f"manifests/{tag}", "HEAD")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None

        raise

    return headers["Docker-Content-Digest"]


def image_tags(image):
    """
    An image's tags.

    :param str image: The image, without its tag

    :return: The tags
    """
    tags = []
    path = "tags/list?n=1000"

    while path:
        headers, body = registry(image, path)
        tags += json.loads(body.decode("utf-8"))["tags"] or []
        following = re.match(r"<([^>]+)>", headers.get("Link") or "")
        path = following.group(1) if following else None

    return tags


def parse_date(text):
    """
    A release date, from the various forms feeds give.

    :param str text: The date (ISO 8601, possibly with Z), or empty

    :return: The date (UTC), or None
    """
    if not text:
        return None

    text = text.replace("Z", "+00:00")
    date = datetime.datetime.fromisoformat(text)

    if date.tzinfo is None:
        date = date.replace(tzinfo=datetime.timezone.utc)

    return date


def releases(target):
    """
    A target's upstream releases (stable ones only): what its feed lists.

    :param dict target: The target's settings

    :return: A list of {"name", "date", "url", "notes"} (name: the tag or
             version as published)
    """
    feed, source = target["feed"], target["source"]
    found = []

    if feed == "github":
        for release in gh_json(f"repos/{source}/releases?per_page=40"):
            if release["draft"] or release["prerelease"]:
                continue

            found.append({
                "name": release["tag_name"],
                "date": parse_date(release["published_at"]),
                "url": release["html_url"],
                "notes": release["body"] or "",
            })
    elif feed == "tags":
        url = source if "://" in source else f"https://github.com/{source}"
        output = subprocess.run(
            ["git", "ls-remote", "--tags", "--refs", url],
            check=True, capture_output=True, text=True,
        ).stdout

        for line in output.splitlines():
            found.append({
                "name": line.split("refs/tags/", 1)[1],
                "date": None,
                "url": url,
                "notes": "",
            })
    elif feed == "pypi":
        data = http_json(f"https://pypi.org/pypi/{source}/json")

        for version, files in data["releases"].items():
            if not files or all(file.get("yanked") for file in files):
                continue

            found.append({
                "name": version,
                "date": parse_date(files[0].get("upload_time_iso_8601")),
                "url": f"https://pypi.org/project/{source}/{version}/",
                "notes": "",
            })
    elif feed == "npm":
        data = http_json(f"https://registry.npmjs.org/{source}")

        for version in data["versions"]:
            found.append({
                "name": version,
                "date": parse_date(data["time"].get(version)),
                "url": f"https://www.npmjs.com/package/{source}/v/{version}",
                "notes": "",
            })
    elif feed == "listing":
        # A download folder's page: every file name its pattern matches
        request = urllib.request.Request(
            source, headers={"User-Agent": USER_AGENT}
        )

        with urllib.request.urlopen(request, timeout=60) as response:
            page = response.read().decode("utf-8", errors="replace")

        pattern = re.compile(target["options"]["match"].strip("^$"))

        for name in sorted({match.group(0)
                            for match in pattern.finditer(page)}):
            found.append({"name": name, "date": None, "url": source,
                          "notes": ""})
    elif feed == "image":
        for tag in image_tags(source):
            found.append({"name": tag, "date": None, "url": "", "notes": ""})
    elif feed == "nodejs":
        for release in http_json("https://nodejs.org/dist/index.json"):
            found.append({
                "name": release["version"],
                "date": parse_date(release["date"]),
                "url": "https://nodejs.org/en/blog/release/"
                + release["version"],
                "notes": "security" if release.get("security") else "",
            })
    else:
        raise ValueError(f"Unknown feed: {feed}")

    return found


def candidates(target):
    """
    The versions a target may move to: its releases whose name matches its
    pattern (stable ones), on its line if it has one.

    :param dict target: The target's settings

    :return: A list of releases, each with "version" and "groups" added
    """
    options = target["options"]
    pattern = re.compile(options.get("match", r"^v?(\d+(?:\.\d+)+)$"))
    shape = options.get("version", "{1}")
    line = options.get("line", "")
    found = []

    for release in releases(target):
        match = pattern.match(release["name"])

        if not match or PRERELEASE.search(release["name"]):
            continue

        groups = ("",) + match.groups()
        version = shape.format(*groups)

        if line and version != line and not version.startswith(line + "."):
            continue

        found.append(dict(release, version=version, groups=groups))

    return found


def current_version(name):
    """
    An app's current upstream version: its apkg.rc's, without its packaging
    revision.

    :param str name: The app

    :return: The version
    """
    text = (REPO / "apps" / name / "apkg.rc").read_text()
    version = plan.read_rc_version(text)

    return re.sub(r"-\d+$", "", version)


def kind(old, new):
    """
    What an update is: major (its first number changes - or its second, for
    a 0.x version), minor (its second) or patch (anything less). A version
    that starts with its year (e.g. Pi-hole's 2026.11.0) says nothing about
    how big a release is: a new year is a minor update.

    :param str old: The current version
    :param str new: The new one

    :return: major, minor or patch
    """
    old_parts = re.split(r"[.\-+]", old)
    new_parts = re.split(r"[.\-+]", new)

    if old_parts[0] != new_parts[0]:
        years = all(
            re.match(r"^20\d\d$", parts[0])
            for parts in (old_parts, new_parts)
        )

        return "minor" if years else "major"

    if len(old_parts) > 1 and len(new_parts) > 1:
        if old_parts[1] != new_parts[1]:
            return "major" if old_parts[0] == "0" else "minor"

    return "patch"


def policy(name, target, update):
    """
    Whether an update may merge by itself once CI passes: a patch or minor
    one, of an app that isn't always reviewed by hand (manual=yes in
    updates.conf), whose release is WAIT_HOURS old - or a security fix. Apps
    without a test suite of their own merge too, on their build and the shared
    package test. A release without a date counts from when its pull request
    was opened (the workflow checks that).

    :param str  name:   The app
    :param dict target: Its settings
    :param dict update: The update (kind, date, security)

    :return: (decision, reason): decision is yes, no or wait
    """
    if target["options"].get("manual") == "yes":
        return "no", "always reviewed by hand (updates.conf)"

    if update["kind"] == "major":
        return "no", "a major version"

    if update["security"]:
        return "yes", "a security fix"

    if update["date"] is None:
        return "wait", f"{WAIT_HOURS} hours after its pull request was opened"

    hours = hours_since(update["date"])

    if hours < WAIT_HOURS:
        return "wait", f"its release is {hours} hour(s) old"

    return "yes", f"a {update['kind']} update, released {hours} hours ago"


def hours_since(date):
    """
    How long ago something happened, in whole hours.

    :param datetime.datetime date: When (UTC)

    :return: The hours
    """
    age = datetime.datetime.now(datetime.timezone.utc) - date

    return int(age.total_seconds() // 3600)


def check(names):
    """
    Each target's update, if it has one (a recipe may have two).

    :param list names: The targets: apps, and recipes as recipe:<id> (all if
                       empty)

    :return: A list of updates (dicts), and a list of problems (text)
    """
    targets = load_conf()
    updates = []
    problems = []

    # (A recipe's images' lines, recipe:<id>/<image>, are checked together)
    for name in names or sorted({key.split("/")[0] for key in targets}):
        if name.startswith("recipe:"):
            try:
                updates += check_recipe(name, targets)
            except (OSError, subprocess.CalledProcessError, ValueError,
                    KeyError) as error:
                problems.append(f"{name}: {error}")

            continue

        target = targets[name]

        if target["feed"] == "none":
            continue

        try:
            current = current_version(name)
            found = candidates(target)
        except (OSError, subprocess.CalledProcessError, ValueError,
                KeyError) as error:
            problems.append(f"{name}: {error}")
            continue

        if not found:
            problems.append(f"{name}: no releases found upstream")
            continue

        newest = max(found, key=lambda item: plan.version_key(item["version"]))

        if plan.version_key(newest["version"]) < plan.version_key(current):
            problems.append(
                f"{name}: upstream's newest ({newest['version']}) is older "
                f"than {current} - is its feed right?"
            )
            continue

        if newest["version"] == current:
            continue

        update = {
            "target": name,
            "current": current,
            "version": newest["version"],
            "kind": kind(current, newest["version"]),
            "date": newest["date"],
            "url": newest["url"],
            "security": bool(SECURITY.search(newest["notes"])),
            "lock": bool(lock_file(name)),
            "branch": f"update/{name}",
            "title": f"Update {name} to {newest['version']}",
        }
        update["auto"], update["reason"] = policy(name, target, update)
        updates.append(update)

    return updates, problems


def recipe_image(name, image):
    """
    An image as a recipe's compose file pins it.

    :param str name:  The recipe (recipe:<id>)
    :param str image: The image, without its tag

    :return: (its tag, its digest - "" if it has none)

    :raises ValueError: When the compose file doesn't have it
    """
    path = REPO / "recipes" / name.split(":")[1] / "compose.yaml"
    match = re.search(
        rf"^ *image: {re.escape(image)}:([\w.-]+)(?:@(sha256:\w+))?$",
        path.read_text(encoding="utf-8"), re.M,
    )

    if not match:
        raise ValueError(f"compose.yaml has no image {image}:<tag>")

    return match.group(1), match.group(2) or ""


def recipe_part(name, part, target):
    """
    One of a recipe's images: its version now, and what it may move to.

    :param str  name:   The recipe (recipe:<id>)
    :param str  part:   The image's name in updates.conf
    :param dict target: Its settings

    :return: (the change that may merge by itself, the one to review), each
             None if there isn't one: {"part", "current", "version", "tag",
             "digest", "kind", "date", "url", "security", "main", "image"}

    :raises ValueError: When its releases can't be told
    """
    options = target["options"]
    image = options.get("image")
    shape = options.get("tag", "{1}")
    digest = ""

    if image:
        tag, digest = recipe_image(name, image)
        before, after = shape.split("{1}")

        if not (tag.startswith(before) and tag.endswith(after)):
            raise ValueError(f"{part}: its tag {tag} isn't like {shape}")

        current = tag[len(before):len(tag) - len(after)]
    else:
        # An image that follows a moving tag: the recipe's own version
        current = re.sub(
            r"-\d+$", "", plan.recipe_version(name.split(":")[1])
        )

    key = plan.version_key(current)
    found = candidates(target)

    if not found:
        raise ValueError(f"{part}: no releases found upstream")

    if max(plan.version_key(item["version"]) for item in found) < key:
        raise ValueError(
            f"{part}: upstream's newest is older than {current} - is its "
            "feed right?"
        )

    newer = sorted(
        (item for item in found if plan.version_key(item["version"]) > key),
        key=lambda item: plan.version_key(item["version"]), reverse=True,
    )
    manual = options.get("manual") == "yes"
    changes = {False: None, True: None}

    for item in newer:
        size = kind(current, item["version"])
        review = manual or size == "major"

        if changes[review]:
            continue

        # Every release it skips counts (a fix may be in an earlier one)
        security = any(
            SECURITY.search(other["notes"]) for other in newer
            if plan.version_key(other["version"])
            <= plan.version_key(item["version"])
        )

        # Left for a later check while it's too new: the recipe's other
        # images don't wait for it
        if (item["date"] is not None and not security
                and hours_since(item["date"]) < WAIT_HOURS):
            continue

        change = {
            "part": part,
            "current": current,
            "version": item["version"],
            "kind": size,
            "date": item["date"],
            "url": item["url"],
            "security": security,
            "main": options.get("main") == "yes",
            "image": image,
        }

        if image:
            change["tag"] = shape.replace("{1}", item["version"])
            change["digest"] = image_digest(image, change["tag"])

            # Released, but its image isn't built yet
            if change["digest"] is None:
                if old_release(change):
                    raise ValueError(
                        f"{part}: {image}:{change['tag']} doesn't exist"
                    )

                continue

        changes[review] = change

    if image and not manual and changes[False] is None:
        now = image_digest(image, tag)

        if now and now != digest:
            changes[False] = {
                "part": part,
                "current": current,
                "version": current,
                "kind": "rebuild",
                "date": None,
                "url": "",
                "security": False,
                "main": False,
                "image": image,
                "tag": tag,
                "digest": now,
            }

    return changes[False], changes[True]


def next_recipe_version(name, targets, changes):
    """
    The version of a recipe's update: its main image's (main=yes) with
    packaging revision 1, or the next revision if that doesn't change; today's
    date for a recipe of several apps.

    :param str  name:    The recipe (recipe:<id>)
    :param dict targets: The update check's settings
    :param list changes: The images' changes

    :return: The version
    """
    current = plan.recipe_version(name.split(":")[1])
    base, _, revision = current.partition("-")

    for change in changes:
        if change["main"]:
            return f"{change['version']}-1"

    if not any(
        target["options"].get("main") == "yes"
        for key, target in targets.items() if key.startswith(f"{name}/")
    ):
        today = datetime.datetime.now(datetime.timezone.utc)
        date = f"{today.year}.{today.month}.{today.day}"

        if plan.version_key(date) > plan.version_key(base):
            return f"{date}-1"

    return f"{base}-{int(revision or 0) + 1}"


def check_recipe(name, targets):
    """
    A recipe's updates: one with every image's newest patch or minor release
    (merged by itself), with the images rebuilt since under the same tag; and
    one to review, with the major versions and the images marked manual=yes -
    kept apart, so that one waiting for a review doesn't hold back the rest
    (e.g. security fixes).

    :param str  name:    The recipe (recipe:<id>)
    :param dict targets: The update check's settings

    :return: Its updates (none, one or two), as check()'s

    :raises ValueError: When an image's releases can't be told: no update is
                        made from the others then
    """
    recipe = name.split(":")[1]
    parts = [
        recipe_part(name, key.split("/", 1)[1], target)
        for key, target in targets.items() if key.startswith(f"{name}/")
    ]

    if not parts:
        raise ValueError("updates.conf has no images for it")

    updates = []

    for review in (False, True):
        changes = [part[review] for part in parts if part[review]]
        released = [item for item in changes if item["kind"] != "rebuild"]

        if not changes:
            continue

        if not released:
            last = git("log", "-1", "--format=%cI", "--",
                       f"recipes/{recipe}/recipe.json")

            if last and hours_since(parse_date(last)) < REBUILD_DAYS * 24:
                continue

        kinds = [item["kind"] for item in released]
        security = any(item["security"] for item in changes)
        undated = any(item["date"] is None for item in released)
        what = ", ".join(
            f"{item['part']} {item['version']}" for item in released
        )
        update = {
            "target": name,
            "current": plan.recipe_version(recipe),
            "version": next_recipe_version(name, targets, changes),
            "kind": next(
                (size for size in ("major", "minor") if size in kinds),
                "patch",
            ),
            "date": None if undated or not released else max(
                item["date"] for item in released
            ),
            "url": next((item["url"] for item in released), ""),
            "security": security,
            "lock": False,
            "branch": f"update/recipe-{recipe}" + ("-review" if review
                                                   else ""),
            # What it changes rather than its version, which may be a date:
            # the same update keeps its pull request from day to day
            "title": f"Update the {recipe} recipe: "
            + (what or "rebuilt images"),
            "changes": changes,
        }

        if review:
            update["auto"] = "no"
            update["reason"] = "a major version" if "major" in kinds else (
                "always reviewed by hand (updates.conf)"
            )
        elif security:
            update["auto"], update["reason"] = "yes", "a security fix"
        elif undated:
            update["auto"] = "wait"
            update["reason"] = (
                f"{WAIT_HOURS} hours after its pull request was opened"
            )
        else:
            update["auto"] = "yes"
            update["reason"] = (
                f"released over {WAIT_HOURS} hours ago" if released
                else "the same versions"
            )

        updates.append(update)

    return updates


def branch_target(branch):
    """
    The target an update's branch is for.

    :param str branch: The branch (e.g. update/grafana, update/recipe-arr or
                       update/recipe-arr-review)

    :return: The target (e.g. grafana or recipe:arr)
    """
    name = branch[len("update/"):]
    match = re.match(r"^recipe-(.+?)(?:-review)?$", name)

    return f"recipe:{match.group(1)}" if match else name


def lock_file(name):
    """
    An app's lock file (its static build's packages, each version with its
    checksum), if its static build keeps one.

    :param str name: The app

    :return: Its path, or None
    """
    script = REPO / "static" / name / "build.sh"

    if not script.is_file():
        return None

    match = re.search(r"^LOCK=/data/(\S+)", script.read_text(), re.M)

    return REPO / match.group(1) if match else None


def set_variable(path, variable, value):
    """
    Sets a shell variable's value where a build script assigns it (VAR=...,
    at the start of a line).

    :param pathlib.Path path:     The script
    :param str          variable: The variable (e.g. VERSION, or
                                  NODE_SHA256[x64])
    :param str          value:    Its new value

    :return: True if it was there
    """
    text = path.read_text()
    pattern = re.compile(rf"^({re.escape(variable)}=)\S*$", re.M)

    if not pattern.search(text):
        return False

    path.write_text(pattern.sub(lambda match: match.group(1) + value, text))

    return True


def assignments(text):
    """
    A build script's plain assignments (VAR=value, no commands), as shell
    lines - to work out its download addresses.

    :param str text: The script

    :return: The lines
    """
    return [
        line for line in text.splitlines()
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=[^ ;&|`$(]*$", line)
    ]


def expand(text, template):
    """
    A download address, as the build script would make it.

    :param str text:     The build script
    :param str template: The address, with its variables (e.g.
                         https://.../v${VERSION}/...)

    :return: The address

    :raises ValueError: When it uses a variable that isn't assigned at the
                        start of a line (e.g. a function's own): without it,
                        the address would be wrong, and look unpublished
    """
    known = {line.partition("=")[0] for line in assignments(text)}
    missing = set(re.findall(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)", template))
    missing -= known

    if missing:
        raise ValueError(f"{template}: can't tell what "
                         f"{', '.join(sorted(missing))} is")

    script = "\n".join(assignments(text) + [f'printf "%s" "{template}"'])

    return subprocess.run(
        ["bash", "-c", script], check=True, capture_output=True, text=True
    ).stdout


def downloads(text):
    """
    A static build's downloads: each fetch (or fetch.sh) call's address and
    the variable holding its SHA256.

    :param str text: The build script

    :return: A list of (address template, SHA256 variable)
    """
    found = []
    joined = text.replace("\\\n", " ")

    for line in joined.splitlines():
        line = line.strip()

        if not re.match(r"^(fetch|sh /data/static/fetch\.sh) ", line):
            continue

        url = re.search(r'"(https?://[^"]+)"', line)
        sha = re.search(r"\$\{([A-Z0-9_]*SHA256)\}", line)

        if url and sha:
            found.append((url.group(1), sha.group(1)))

    return found


def sha256_of(url):
    """
    Downloads a file and hashes it.

    :param str url: Its address

    :return: Its SHA256 (hex)
    """
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    digest = hashlib.sha256()

    with urllib.request.urlopen(request, timeout=600) as response:
        while True:
            block = response.read(1 << 20)

            if not block:
                break

            digest.update(block)

    return digest.hexdigest()


def pinned_version(url, field):
    """
    The version of something else that a release pins in a JSON file of its
    source (e.g. Audiobookshelf's React client, in its package.json).

    :param str url:   The file's address
    :param str field: The field holding the version (e.g. v1.1.0, or
                      pnpm@12.29.0 - a checksum may follow it, after a +)

    :return: The version alone

    :raises ValueError: When the field is missing, or isn't a version
    """
    value = http_json(url).get(field)
    match = re.fullmatch(r"(?:[a-z-]+@)?v?(\d+(?:\.\d+)+)(?:\+\S+)?",
                         str(value))

    if not match:
        raise ValueError(f"{url}: {field} isn't a version: {value}")

    return match.group(1)


def wheel_sha256(package, version):
    """
    A PyPI package's wheel's SHA256, as PyPI publishes it.

    :param str package: The package
    :param str version: Its version

    :return: The SHA256 (hex)

    :raises ValueError: When the version has no wheel for any platform
    """
    data = http_json(f"https://pypi.org/pypi/{package}/{version}/json")

    for file in data["urls"]:
        if file["packagetype"] == "bdist_wheel" and file["filename"].endswith(
                "-none-any.whl"):
            return file["digests"]["sha256"]

    raise ValueError(f"{package} {version} has no wheel for any platform")


def set_apkg_version(name, version):
    """
    Sets an app's version in its apkg.rc (its tab-aligned Version line), with
    no packaging revision.

    :param str name:    The app
    :param str version: The version
    """
    path = REPO / "apps" / name / "apkg.rc"
    text = path.read_text()
    path.write_text(
        re.sub(r"^(Version:\s*)\S+$", lambda m: m.group(1) + version, text,
               count=1, flags=re.M)
    )


def replace_version(text, old, version):
    """
    Replaces a version in a text: as written, and with its dots escaped in a
    regular expression (e.g. grep '^ruby 4\\.0\\.9 ').

    :param str text:    The text
    :param str old:     The old version
    :param str version: The new one

    :return: The text with the new one
    """
    replacements = [
        (re.compile(rf"(?<![0-9.]){re.escape(old)}(?![0-9])"), version),
    ]

    if "." in old:
        escaped_old = old.replace(".", "\\.")
        escaped_new = version.replace(".", "\\.")
        replacements.append((
            re.compile(rf"(?<![0-9.\\]){re.escape(escaped_old)}(?![0-9])"),
            escaped_new,
        ))

    for pattern, new in replacements:
        # (a function: the new text's backslashes are its own)
        text = pattern.sub(lambda match, new=new: new, text)

    return text


def apply_recipe(update):
    """
    Makes a recipe's update in the working tree: its images' tags and digests
    in compose.yaml, its version in recipe.json and - when its main image's
    version changes - the old version wherever the recipe and its test say it
    (except where they say what was tested by hand).

    :param dict update: The update, from check_recipe()

    :return: The files changed
    """
    recipe = update["target"].split(":")[1]
    folder = REPO / "recipes" / recipe
    changed = set()
    compose = folder / "compose.yaml"
    text = compose.read_text(encoding="utf-8")

    for change in update["changes"]:
        if change["image"]:
            text = re.sub(
                rf"^( *image: {re.escape(change['image'])}):\S+$",
                rf"\g<1>:{change['tag']}@{change['digest']}", text,
                flags=re.M,
            )

    if text != compose.read_text(encoding="utf-8"):
        compose.write_text(text, encoding="utf-8")
        changed.add(str(compose.relative_to(REPO)))

    files = [path for path in sorted(folder.glob("**/*")) if path.is_file()]
    test = REPO / "tests" / "store" / "bin" / f"test_{recipe}.sh"

    if test.is_file():
        files.append(test)

    for change in update["changes"]:
        if not change["main"]:
            continue

        for path in files:
            try:
                text = path.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue

            new_text = "".join(
                line if "Tested on" in line
                else replace_version(line, change["current"],
                                     change["version"])
                for line in text.splitlines(keepends=True)
            )

            if new_text != text:
                path.write_text(new_text, encoding="utf-8")
                changed.add(str(path.relative_to(REPO)))

    path = folder / "recipe.json"
    text = path.read_text(encoding="utf-8")
    path.write_text(
        re.sub(r'("version":\s*)"[^"]*"',
               lambda match: f'{match.group(1)}"{update["version"]}"', text,
               count=1),
        encoding="utf-8",
    )
    changed.add(str(path.relative_to(REPO)))

    return sorted(changed)


def apply(name, version):
    """
    Updates an app to a version in the working tree (see the module's
    description).

    :param str name:    The app
    :param str version: The version (one check() offered)

    :return: The files changed, and whether its lock file was removed
    """
    targets = load_conf()
    target = targets[name]
    options = target["options"]
    old = current_version(name)
    release = next(
        (item for item in candidates(target) if item["version"] == version),
        None,
    )

    if release is None:
        raise ValueError(f"{name}: {version} isn't one of its releases")

    changed = set()
    set_apkg_version(name, version)
    changed.add(f"apps/{name}/apkg.rc")
    values = {}

    if options.get("static", "yes") == "yes":
        values["VERSION"] = version

    # Other values its version sets (e.g. OpenSSH's 10.6p2 next to 10.6.2)
    for key, shape in options.items():
        if key.startswith("set."):
            values[key[4:]] = shape.format(*release["groups"])

        # Values the new version pins itself, in a JSON file of its source
        # (json.<VAR>=<address with {version}>#<field>)
        if key.startswith("json."):
            url, _, field = shape.replace("{version}", version).partition("#")
            values[key[5:]] = pinned_version(url, field)

    scripts = [
        path for path in (REPO / "static" / name / "build.sh",
                          REPO / "apps" / name / "build.sh")
        if path.is_file()
    ]

    for path in scripts:
        for variable, value in values.items():
            if set_variable(path, variable, value):
                changed.add(str(path.relative_to(REPO)))

    # The checksums of the downloads whose addresses changed
    for path in scripts:
        text = path.read_text()

        for template, sha_variable in downloads(text):
            uses = re.findall(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)", template)

            if not any(variable in values for variable in uses):
                continue

            url = expand(text, template)
            set_variable(path, sha_variable, sha256_of(url))
            changed.add(str(path.relative_to(REPO)))

        # Its wheel's checksum, as PyPI publishes it (wheel=<VAR>)
        if "wheel" in options:
            if set_variable(path, options["wheel"],
                            wheel_sha256(target["source"], version)):
                changed.add(str(path.relative_to(REPO)))

        # Pins the app's own build checks (pin.<VAR>=<address with
        # {version}>)
        for key, url in options.items():
            if key.startswith("pin."):
                if set_variable(path, key[4:], sha256_of(
                        url.replace("{version}", version))):
                    changed.add(str(path.relative_to(REPO)))

    # The old version in its test suite (where it checks what it runs)
    for path in sorted((REPO / "tests" / name).glob("**/*")):
        if path.is_file():
            text = path.read_text(errors="replace")
            new_text = replace_version(text, old, version)

            if new_text != text:
                path.write_text(new_text)
                changed.add(str(path.relative_to(REPO)))

    lock = lock_file(name)

    if lock and lock.is_file():
        lock.unlink()
        changed.add(str(lock.relative_to(REPO)))

    return sorted(changed), bool(lock)


def git(*args):
    """
    Runs git in the repository.

    :param str args: Its arguments

    :return: Its output
    """
    return subprocess.run(
        ["git", *args], cwd=REPO, check=True, capture_output=True, text=True
    ).stdout.strip()


def gh(*args):
    """
    Runs gh in the repository (GH_TOKEN: the bot's, so that its pull
    requests run CI).

    :param str args: Its arguments

    :return: Its output
    """
    return subprocess.run(
        ["gh", *args], cwd=REPO, check=True, capture_output=True, text=True
    ).stdout.strip()


def pr_body(update, decision, reason):
    """
    An update's pull request description.

    :param dict update:   The update
    :param str  decision: Whether it merges by itself (yes, no, wait)
    :param str  reason:   Why

    :return: The description (Markdown)
    """
    date = update["date"]
    released = date.strftime("%Y-%m-%d") if date else "not given"
    merge = {
        "yes": "Merged by the update check once CI passes",
        "wait": "Merged by the update check once CI passes and it's old "
        "enough",
        "no": "Waits for you to review and merge it",
    }[decision]

    if "changes" in update:
        lines = [
            f"**The {update['target'].split(':')[1]} recipe**: "
            f"{update['current']} → **{update['version']}**"
            f"{' (security fix)' if update['security'] else ''}",
            "",
            "| Image | From | To | |",
            "|---|---|---|---|",
        ]

        for item in update["changes"]:
            what = item["kind"] + (
                ", security fix" if item["security"] else ""
            )

            if item["url"]:
                what += f" - [release notes]({item['url']})"

            lines.append(
                f"| {item['part']} | {item['current']} | {item['version']} "
                f"| {what} |"
            )

        return "\n".join(lines + [
            "",
            f"- {merge}: {reason}.",
            "- Made by the daily update check (`ci/updates.py`, settings in "
            "`ci/updates.conf`). Newer releases replace this pull request's "
            "changes.",
        ])

    return "\n".join([
        f"**{update['target']}**: {update['current']} → "
        f"**{update['version']}** ({update['kind']} update"
        f"{', security fix' if update['security'] else ''})",
        "",
        f"- Released: {released} - [release notes]({update['url']})",
        f"- {merge}: {reason}.",
        "- Made by the daily update check (`ci/updates.py`, settings in "
        "`ci/updates.conf`). A newer release replaces this pull request's "
        "changes.",
    ])


def labels_for(update, decision):
    """
    An update's pull request labels.

    :param dict update:   The update
    :param str  decision: Whether it merges by itself (yes, no, wait)

    :return: The labels
    """
    labels = ["automatic update"]

    if update["security"]:
        labels.append("security")

    if decision == "no":
        labels.append("review needed")

    return labels


LABELS = {
    "automatic update": ("0e8a16", "Made by the daily update check"),
    "security": ("d93f0b", "A security fix"),
    "review needed": ("fbca04", "An update that doesn't merge by itself"),
}


def run(limit):
    """
    The update check's work, in CI (see README.md, Updates): a pull request
    per update (branch update/<app> or update/recipe-<id>, replaced by a
    newer release, and made again from main when it conflicts with it),
    merged where the policy allows once CI has passed; update pull requests
    no longer needed (the app updated another way) closed.

    :param int limit: At most this many pull requests made or changed

    :return: The problems found (text)
    """
    updates, problems = check([])

    for name, (colour, text) in LABELS.items():
        gh("label", "create", name, "--color", colour, "--description", text,
           "--force")

    open_prs = {
        pr["headRefName"]: pr
        for pr in json.loads(gh(
            "pr", "list", "--state", "open", "--label", "automatic update",
            "--json", "number,headRefName,title,createdAt", "--limit", "200",
        ))
    }
    wanted = {update["branch"] for update in updates}
    # (Those whose check failed are kept: they may still be needed)
    failed = {problem.split(": ")[0] for problem in problems}

    for branch, pr in open_prs.items():
        if branch not in wanted and branch_target(branch) not in failed:
            gh("pr", "close", str(pr["number"]), "--delete-branch",
               "--comment", "No longer needed: it's up to date.")

    touched = 0

    for update in updates:
        name, version = update["target"], update["version"]
        branch = update["branch"]
        title = update["title"]
        decision, reason = update["auto"], update["reason"]
        pr = open_prs.get(branch)
        # Its pull request made again from main when main has changed the
        # same lines since (e.g. the app's packaging revision raised by hand):
        # it can't be merged as it is, and would wait for ever
        conflicting = (
            pr is not None
            and pr["title"] == title
            and pr_state(pr["number"]).get("mergeable") == "CONFLICTING"
        )

        if conflicting:
            print(f"{name} {version}: #{pr['number']} conflicts with main -"
                  " made again from it")

        # Made again from main when its CI failed and main has changed since
        # (e.g. a fix to how updates are made, or to its build or tests): the
        # same version would otherwise keep its failed run for ever
        stale = (
            pr is not None
            and not conflicting
            and pr["title"] == title
            and ((ci_failed(pr["number"]) and main_changed_since(branch))
                 or overtaken(update))
        )

        if stale:
            print(f"{name} {version}: #{pr['number']} failed CI and main has "
                  "changed since, or main has its version already - made "
                  "again from it")

        if pr is None or pr["title"] != title or conflicting or stale:
            if touched >= limit:
                continue

            touched += 1
            git("checkout", "-B", branch, "origin/main")

            try:
                if "changes" in update:
                    changed, lock = apply_recipe(update), False
                else:
                    changed, lock = apply(name, version)

                # Its lock file, written again by its static build
                if lock:
                    subprocess.run(
                        ["./build_static.sh", name, "amd64"], cwd=REPO,
                        check=True,
                    )
                    changed.append(str(lock_file(name).relative_to(REPO)))
            except urllib.error.HTTPError as error:
                git("checkout", "-f", "origin/main")

                if error.code == 404 and not old_release(update):
                    print(f"{name} {version}: not published yet ({error.url}"
                          " is missing) - tried again next run")
                else:
                    problems.append(f"{name} {version}: {error} ({error.url})")

                continue
            except (OSError, subprocess.CalledProcessError,
                    ValueError) as error:
                problems.append(f"{name} {version}: {error}")
                git("checkout", "-f", "origin/main")
                continue

            git("add", "--all", "--", *changed)
            git("commit", "-m", f"{title}\n\n{update['url']}")
            git("push", "--force", "origin", branch)
            body = pr_body(update, decision, reason)

            if pr is None:
                gh("pr", "create", "--base", "main", "--head", branch,
                   "--title", title, "--body", body,
                   *[arg for label in labels_for(update, decision)
                     for arg in ("--label", label)])
                pr = json.loads(gh("pr", "view", branch, "--json",
                                   "number,createdAt"))
            else:
                gh("pr", "edit", str(pr["number"]), "--title", title,
                   "--body", body,
                   *[arg for label in labels_for(update, decision)
                     for arg in ("--add-label", label)])

            git("checkout", "-f", "origin/main")

        merge_pr(update, pr)

    return problems


def overtaken(update):
    """
    Whether a recipe's update pull request has a version that main already
    has, or a newer one (its other update was merged, the same day): merged
    as it is, the Store wouldn't offer it.

    :param dict update: The update

    :return: True if it has
    """
    if "changes" not in update:
        return False

    recipe = update["target"].split(":")[1]

    theirs = plan.recipe_version(recipe, f"origin/{update['branch']}")

    return theirs != "" and (
        plan.version_key(theirs) <= plan.version_key(update["current"])
    )


def old_release(update):
    """
    Whether a release is old enough that a missing download is a problem,
    rather than not published yet.

    :param dict update: The update (date)

    :return: True if it is
    """
    return (
        update["date"] is not None
        and hours_since(update["date"]) >= UNPUBLISHED_HOURS
    )


def merge_pr(update, pr):
    """
    Merges an update's pull request if the policy allows it and CI has passed
    on its latest changes, saying what it did.

    :param dict update: The update (its auto and reason from policy())
    :param dict pr:     Its pull request (number, createdAt)

    :return: True if it was merged
    """
    name, version = update["target"], update["version"]
    decision, reason = update["auto"], update["reason"]

    # A release without a date: counted from its pull request
    if decision == "wait" and update["date"] is None:
        if hours_since(parse_date(pr["createdAt"])) >= WAIT_HOURS:
            decision = "yes"

    if decision != "yes":
        print(f"{name} {version}: not merged ({reason})")

        return False

    if overtaken(update):
        print(f"{name} {version}: not merged (#{pr['number']}: main has its "
              "version already - the next update check makes it again)")

        return False

    passed, why = ci_passed(pr["number"])

    if not passed:
        print(f"{name} {version}: not merged yet (#{pr['number']}: {why})")

        return False

    gh("pr", "merge", str(pr["number"]), "--squash", "--delete-branch")
    print(f"{name} {version}: merged (#{pr['number']})")

    return True


def merge(branch=None):
    """
    Only the merging (see the module's description): each open update pull
    request - or the one on branch - checked against its app's newest release
    (made by the update check: the same title), and merged where the policy
    allows once CI has passed. Pull requests from forks, or that a newer
    release has overtaken, are left for the next update check.

    :param str branch: Only this pull request's branch (e.g. update/grafana)

    :return: The problems found (text)
    """
    prs = [
        pr for pr in json.loads(gh(
            "pr", "list", "--state", "open", "--label", "automatic update",
            "--json", "number,headRefName,title,createdAt,isCrossRepository",
            "--limit", "200",
        ))
        if pr["headRefName"].startswith("update/")
        and not pr["isCrossRepository"]
        and (branch is None or pr["headRefName"] == branch)
    ]

    if not prs:
        where = f" on {branch}" if branch else ""
        print(f"No open update pull request{where}")

        return []

    names = {branch_target(pr["headRefName"]) for pr in prs}
    known = {name.split("/")[0] for name in load_conf()}
    updates, problems = check(sorted(names & known))
    by_branch = {update["branch"]: update for update in updates}

    for pr in prs:
        name = branch_target(pr["headRefName"])
        update = by_branch.get(pr["headRefName"])

        if update is None:
            print(f"{name}: #{pr['number']} - no update found for it now")
        elif pr["title"] != update["title"]:
            print(f"{name}: #{pr['number']} is for an older release "
                  f"({update['title']} now) - the next update check replaces "
                  "it")
        else:
            merge_pr(update, pr)

    return problems


def pr_state(number):
    """
    A pull request's checks and whether it can be merged. GitHub works out
    whether a pull request can be merged only when it's asked (UNKNOWN until
    then - e.g. the first time after main has changed), so an UNKNOWN answer
    is asked again, for up to a minute.

    :param int number: The pull request

    :return: Its statusCheckRollup and mergeable (MERGEABLE, CONFLICTING or
             UNKNOWN), as gh gives them
    """
    for _ in range(12):
        checks = json.loads(gh(
            "pr", "view", str(number), "--json", "statusCheckRollup,mergeable"
        ))

        if checks.get("mergeable") != "UNKNOWN":
            break

        time.sleep(5)

    return checks


def ci_passed(number):
    """
    Whether a pull request's required check (build-test-release's result
    job) has passed on its latest changes. The bot may bypass the branch's
    rules, so GitHub's own auto-merge isn't used: it merges itself, only
    then.

    :param int number: The pull request

    :return: (passed, why not): passed is True if it has
    """
    checks = pr_state(number)

    if checks.get("mergeable") != "MERGEABLE":
        return False, f"GitHub says: {checks.get('mergeable')}"

    result = [
        check.get("conclusion") or check.get("status") or "?"
        for check in checks["statusCheckRollup"]
        if check.get("name") == "result"
    ]

    if "SUCCESS" in result:
        return True, ""

    return False, f"CI's result: {', '.join(result) or 'not run yet'}"


def ci_failed(number):
    """
    Whether a pull request's required check (build-test-release's result
    job) has finished and failed on its latest changes.

    :param int number: The pull request

    :return: True if it has
    """
    result = [
        check.get("conclusion") or ""
        for check in pr_state(number).get("statusCheckRollup") or []
        if check.get("name") == "result"
    ]

    return bool(result) and "SUCCESS" not in result and any(
        conclusion in ("FAILURE", "TIMED_OUT", "CANCELLED")
        for conclusion in result
    )


def main_changed_since(branch):
    """
    Whether main has commits that an update's branch was made without,
    leaving out the release run's own (store.json, [skip ci]).

    :param str branch: The update's branch (e.g. update/ruby)

    :return: True if it has
    """
    try:
        base = git("merge-base", "origin/main", f"origin/{branch}").strip()
    except subprocess.CalledProcessError:
        return False

    newer = git("log", "--format=%H", "--invert-grep", "--grep=\\[skip ci\\]",
                f"{base}..origin/main")

    return bool(newer.strip())


def main():
    """
    Runs the command the command line names.
    """
    parser = argparse.ArgumentParser(description="The daily update check")
    steps = parser.add_subparsers(dest="step", required=True)
    step = steps.add_parser("check")
    step.add_argument("--json", action="store_true")
    step.add_argument("targets", nargs="*")
    step = steps.add_parser("run")
    step.add_argument("--limit", type=int, default=10)
    step = steps.add_parser("merge")
    step.add_argument("branch", nargs="?")
    step = steps.add_parser("apply")
    step.add_argument("target")
    step.add_argument("version", nargs="?")
    args = parser.parse_args()

    if args.step == "check":
        updates, problems = check(args.targets)

        if args.json:
            for update in updates:
                date = update["date"]
                update["date"] = date.isoformat() if date else None

                for item in update.get("changes", []):
                    date = item["date"]
                    item["date"] = date.isoformat() if date else None

            print(json.dumps({"updates": updates, "problems": problems},
                             indent=2))
        else:
            for update in updates:
                print(f"{update['target']}: {update['current']} -> "
                      f"{update['version']} ({update['kind']}"
                      f"{', security' if update['security'] else ''}) "
                      f"auto merge: {update['auto']} - {update['reason']}")

                for item in update.get("changes", []):
                    print(f"    {item['part']}: {item['current']} -> "
                          f"{item['version']} ({item['kind']}"
                          f"{', security' if item['security'] else ''})")

            for problem in problems:
                print(f"PROBLEM {problem}")
    elif args.step in ("run", "merge"):
        if args.step == "run":
            problems = run(args.limit)
        else:
            problems = merge(args.branch)

        for problem in problems:
            print(f"PROBLEM {problem}")
    else:
        if args.target.startswith("recipe:"):
            updates, problems = check([args.target])
            review = args.version == "review"
            update = next(
                (item for item in updates
                 if item["branch"].endswith("-review") == review), None,
            )

            if update is None:
                sys.exit("\n".join(problems) or "No such update")

            changed, lock = apply_recipe(update), False
        elif args.version:
            changed, lock = apply(args.target, args.version)
        else:
            parser.error("which version?")

        for path in changed:
            print(path)

        if lock:
            print("lock")


if __name__ == "__main__":
    main()
