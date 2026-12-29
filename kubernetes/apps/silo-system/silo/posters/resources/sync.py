"""Copy the Jellyfin posters that Posteryard renders to Silo."""

import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from collections import defaultdict
from pathlib import Path

JELLYFIN_URL = os.environ["JELLYFIN_URL"]
SILO_URL = os.environ["SILO_URL"] + "/api/v2"
LIBRARIES = os.environ["LIBRARIES"].split(",")
DRY_RUN = os.environ["DRY_RUN"] != "false"
STATE = Path(os.environ["STATE_FILE"])

JELLYFIN = {"Authorization": f'MediaBrowser Token="{os.environ["JELLYFIN_API_KEY"]}"'}
SILO = {"Authorization": f"Bearer {os.environ['SILO_API_KEY']}"}


def request(url, headers, data=None):
    for attempt in range(6):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data, headers), timeout=60) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            if error.code != 429 or attempt == 5:
                raise
            time.sleep(int(error.headers.get("Retry-After", 10)))


def get(url, headers, **params):
    return json.loads(request(f"{url}?{urllib.parse.urlencode(params)}", headers))


def jellyfin_items():
    folders = {f["Name"]: f["ItemId"] for f in get(f"{JELLYFIN_URL}/Library/VirtualFolders", JELLYFIN)}
    for library in LIBRARIES:
        yield from get(
            f"{JELLYFIN_URL}/Items",
            JELLYFIN,
            ParentId=folders[library],
            Recursive="true",
            IncludeItemTypes="Movie,Series,Season",
            CollapseBoxSetItems="false",
            Fields="ProviderIds",
        )["Items"]


def silo_items(kind):
    params = {"type": kind, "limit": 200}
    while True:
        body = get(f"{SILO_URL}/admin/catalog/items", SILO, **params)
        yield from body["items"]
        if not body["page"]["has_more"]:
            return
        params["cursor"] = body["page"]["next_cursor"]


def upload(content_id, image):
    boundary = uuid.uuid4().hex
    body = (
        f'--{boundary}\r\nContent-Disposition: form-data; name="type"\r\n\r\nposter\r\n'
        f'--{boundary}\r\nContent-Disposition: form-data; name="image"; filename="poster"\r\n'
        "Content-Type: application/octet-stream\r\n\r\n"
    ).encode() + image + f"\r\n--{boundary}--\r\n".encode()
    headers = SILO | {"Content-Type": f"multipart/form-data; boundary={boundary}"}
    request(f"{SILO_URL}/admin/items/{urllib.parse.quote(content_id, safe='')}/images/upload", headers, body)


def matches():
    """Yield (title, Jellyfin item, Silo content id) for every title in both servers."""
    titles, seasons = defaultdict(list), defaultdict(list)
    for item in jellyfin_items():
        if item["Type"] == "Season":
            seasons[item["SeriesId"]].append(item)
        elif item["Type"] in ("Movie", "Series"):
            titles[item["Type"].lower(), item.get("ProviderIds", {}).get("Tmdb")].append(item)

    profile = next(p["id"] for p in get(f"{SILO_URL}/profiles", SILO)["items"] if p["is_primary"])
    for kind in ("movie", "series"):
        for target in silo_items(kind):
            found = titles[kind, target["tmdb_id"]] if target.get("tmdb_id") else []
            if len(found) != 1:
                print(f"skipped, {len(found)} Jellyfin matches: {target['title']}")
                continue
            item, content_id = found[0], target["content_id"]
            yield target["title"], item, content_id
            if not seasons[item["Id"]]:
                continue
            path = f"{SILO_URL}/catalog/series/{urllib.parse.quote(content_id, safe='')}/seasons"
            listing = get(path, SILO | {"X-Profile-Id": profile}, include_artwork="false")
            numbers = {s["season_number"]: s["content_id"] for s in listing["items"]}
            for season in seasons[item["Id"]]:
                if season.get("IndexNumber") in numbers:
                    yield f"{target['title']} · {season['Name']}", season, numbers[season["IndexNumber"]]


def main():
    state = json.loads(STATE.read_text()) if STATE.exists() else {}
    matched = changed = failed = 0
    for title, item, content_id in matches():
        matched += 1
        tag = item.get("ImageTags", {}).get("Primary")
        if not tag or state.get(content_id) == tag:
            continue
        if DRY_RUN:
            print(f"would upload: {title} -> {content_id}")
            changed += 1
            continue
        try:
            upload(content_id, request(f"{JELLYFIN_URL}/Items/{item['Id']}/Images/Primary", JELLYFIN))
        except urllib.error.HTTPError as error:
            print(f"failed: {title}: HTTP {error.code} {error.read(300).decode(errors='replace')}")
            failed += 1
            continue
        state[content_id] = tag
        STATE.write_text(json.dumps(state))
        print(f"uploaded: {title}")
        changed += 1
    print(f"matched={matched} {'would_upload' if DRY_RUN else 'uploaded'}={changed} failed={failed}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
