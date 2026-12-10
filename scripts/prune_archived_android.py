#!/usr/bin/env python3
"""Operator-only Annotations APK retention after verified archive + activation.

Uses existing trusted LAN admin/FSM routes. No Linux artifacts are selected.
GitHub-generated SHA-256 + size and a real archive byte probe gate each removal.
A private journal retains physical Drive IDs across partial cleanup failures.
"""
from __future__ import annotations
import argparse
import hashlib
import string
import json
import os
from pathlib import Path
import sqlite3
import sys
import subprocess
import time
from urllib.parse import urlsplit

REPO = "wilsonborba/annotations"
APK_MIME = "application/vnd.android.package-archive"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def drive_identity_evidence(item, actual):
    require("size" in actual, "Drive size metadata is missing")
    require(int(actual["size"]) == item["size_bytes"], "Drive size differs from archived owning index")
    require(actual.get("id") == item["drive_file_id"], "Drive physical identity differs")
    props = actual.get("appProperties", {})
    require(props.get("fsm_app") in (None, "annotations"), "Drive ownership contradicts Annotations index")
    if "fsm_sha256" in props:
        require(props["fsm_sha256"] == item["checksum_sha256"], "Drive digest property differs")
        return "Drive digest/size plus owning index and GitHub digest"
    return "Legacy no Drive digest property: verified owning index, actual Drive size/id and GitHub digest/download probe"


def archive_map(releases):
    result = {}
    for release in releases:
        if release.get("draft") or not release.get("published_at"):
            continue
        for asset in release.get("assets", []):
            digest = asset.get("digest") or ""
            url = asset.get("browser_download_url", "")
            if not (digest.startswith("sha256:") and len(digest) == 71
                    and all(c in string.hexdigits for c in digest[7:])
                    and asset.get("name", "").endswith(".apk")
                    and url.startswith(f"https://github.com/{REPO}/releases/download/")):
                continue
            result[(digest[7:].lower(), asset["size"])] = {
                "tag": release["tag_name"], "url": url, "digest": digest[7:].lower(),
                "size": asset["size"],
            }
    return result


def candidates(items, active_key, protected_linux, archives):
    eligible, unmatched = [], []
    for item in items:
        if (item["key"] == active_key or item["key"] in protected_linux
                or item.get("app") != "annotations" or item.get("album") != "app-releases"
                or not item.get("filename", "").lower().endswith(".apk")
                or item.get("content_type") != APK_MIME):
            continue
        proof = archives.get((item["checksum_sha256"], item["size_bytes"]))
        (eligible if proof else unmatched).append({**item, "archive": proof})
    return eligible, unmatched


def atomic_json(path, value):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temp = path.with_name(path.name + ".pending")
    temp.write_text(json.dumps(value, indent=2) + "\n")
    temp.chmod(0o600)
    os.replace(temp, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, default=Path(__file__).resolve().parents[3])
    parser.add_argument("--require-current-version", required=True)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--api-deployment-receipt", type=Path, default=Path.home()/".cache/asodya-delivery-dec10/annotations-api-current-deployment.json")
    parser.add_argument("--max-deletes", type=int, default=100)
    parser.add_argument("--journal", type=Path, default=Path.home()/".cache/asodya-delivery-dec10/annotations-apk-prune-private.json")
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    require(args.max_deletes > 0, "max-deletes must be positive")
    # The publisher activation step uses this same app-specific lock.
    import fcntl
    release_lock = Path.home()/".cache/asodya-delivery-dec10/annotations-release.lock"
    release_lock.parent.mkdir(parents=True, exist_ok=True)
    held_release_lock = release_lock.open("a+")
    release_lock.chmod(0o600)
    try:
        fcntl.flock(held_release_lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise RuntimeError("Another Annotations activation/retention operation owns the release lock") from None
    import httpx
    from dotenv import dotenv_values
    api_repo = args.workspace/"annotations/annotations_api"
    fsm_repo = args.workspace/"fsm"
    sys.path.insert(0, str(fsm_repo))
    from src.core.settings import load_settings
    from src.dal.remote.google_drive import GoogleDriveClient, FILES_URL
    cfg = dotenv_values(api_repo/".env")
    # load_settings resolves FSM's own environment without copying any secrets.
    previous = Path.cwd()
    os.chdir(fsm_repo)
    try:
        settings = load_settings()
    finally:
        os.chdir(previous)
    require(settings.gdrive is not None, 'Expected the established Drive backend')
    fsm_url = cfg["FSM_URL"].rstrip("/")
    require(urlsplit(fsm_url).hostname in ('localhost', '127.0.0.1'), 'Retention invariant failed')
    admin = {"x-access-level": "1", "x-uuid": "release-manager"}
    fsm_auth = {"Authorization": "Bearer " + cfg["FSM_API_KEY"]}
    api_url = "http://127.0.0.1:8111"
    db_path = settings.data_root/"fsm.db"

    def index():
        db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        db.row_factory = sqlite3.Row
        try:
            return [dict(row) for row in db.execute("""SELECT m.app,m.key,m.album,m.filename,
                b.blob_id,b.size_bytes,b.content_type,b.content_hash AS checksum_sha256,
                b.refcount,b.drive_file_id FROM media_items m JOIN blobs b ON b.blob_id=m.blob_id
                WHERE m.app='annotations' AND m.album='app-releases'""")]
        finally:
            db.close()

    def refs(file_id):
        db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        try:
            return db.execute("SELECT COUNT(*) FROM blobs WHERE drive_file_id=?", (file_id,)).fetchone()[0] + db.execute("SELECT COUNT(*) FROM objects WHERE drive_file_id=?", (file_id,)).fetchone()[0]
        finally:
            db.close()

    state = json.loads(args.journal.read_text()) if args.journal.exists() else {"entries": {}}
    summary = {"app": "annotations", "platform": "android", "current_version": args.require_current_version,
               "apply": args.apply, "archive_evidence": "GitHub asset SHA-256/size plus real download probe",
               "removed_aliases": [], "physical_drive_deletes": [], "unmatched_preserved": [],
               "shared_blobs_preserved": [], "reported_drive_quota": "not queried; not inferred from deleted-byte totals"}
    with httpx.Client(timeout=30, follow_redirects=False) as local, httpx.Client(timeout=30, follow_redirects=True) as public, httpx.Client() as drive_http:
        drive = GoogleDriveClient(settings.gdrive, http=drive_http)
        def api(path, method="GET"):
            response = local.request(method, api_url+path, headers=admin)
            if method == "DELETE" and response.status_code == 404:
                return None
            response.raise_for_status()
            return response.json() if response.content else None
        def current():
            rows = api("/admin/downloads/android")["releases"]
            active = [r for r in rows if r["is_active"]]
            require(len(active) == 1 and active[0]['version'] == args.require_current_version, 'Active release changed; stop retention')
            return active[0], rows
        if args.apply:
            deployed = json.loads(args.api_deployment_receipt.read_text())
            require(deployed.get("active_android_deletion_guard") is True, "A verified backend active-APK deletion guard is required")
            pid = subprocess.check_output(["systemctl", "show", "annotations-api", "-p", "MainPID", "--value"], text=True).strip()
            running_hash = hashlib.sha256(Path("/proc", pid, "exe").read_bytes()).hexdigest()
            require(running_hash == deployed["running_sha256"], "Backend changed since guard verification; stop retention")
        active, releases = current()
        current_key = active["fsm_key"]
        archives_raw = public.get(f"https://api.github.com/repos/{REPO}/releases?per_page=100", headers={"Accept": "application/vnd.github+json"})
        archives_raw.raise_for_status()
        archives = archive_map(archives_raw.json())
        require((active['sha256'], active['size_bytes']) in archives, 'Current APK is not archived; preserve every prior APK')
        linux = {row["fsm_key"] for row in api("/admin/downloads/linux-x64")["releases"]}
        eligible, unmatched = candidates(index(), current_key, linux, archives)
        summary["unmatched_preserved"] = [{"sha256": i["checksum_sha256"], "size_bytes": i["size_bytes"]} for i in unmatched]
        summary["eligible_candidates"] = [{"sha256": i["checksum_sha256"], "size_bytes": i["size_bytes"], "archive_tag": i["archive"]["tag"]} for i in eligible]
        pending = [e for e in state["entries"].values() if e.get("status") != "complete" and e["key"] != current_key]
        known = {e["key"] for e in eligible}
        for item in pending:
            proof = archives.get((item["checksum_sha256"], item["size_bytes"]))
            if item["key"] not in known and item["key"] not in linux and proof:
                eligible.append({**item, "archive": proof})
        def verify_current_download():
            digest = hashlib.sha256()
            total = 0
            started = time.monotonic()
            with public.stream("GET", "https://api.asodya.com/apps/annotations/v1/downloads/android/apk", headers={"User-Agent": "Mozilla/5.0 AsodyaWorkflowCheck/1.0"}) as response:
                response.raise_for_status()
                for chunk in response.iter_bytes(65536):
                    total += len(chunk)
                    digest.update(chunk)
                    ahead = total/(3*1024*1024) - (time.monotonic()-started)
                    if ahead > 0:
                        time.sleep(ahead)
            require(total == active['size_bytes'] and digest.hexdigest() == active['sha256'], 'Current public APK full download differs; stop retention')
            return {"sha256": digest.hexdigest(), "size_bytes": total, "full_public_download_verified": True}
        if args.apply and eligible:
            summary["current_before"] = verify_current_download()
        for item in eligible[:args.max_deletes]:
            proof = item["archive"]
            with public.stream("GET", proof["url"], headers={"Range": "bytes=0-3"}) as archived:
                archived.raise_for_status()
                length = archived.headers.get("content-range", "").split("/")[-1] if archived.status_code == 206 else archived.headers.get("content-length")
                require(int(length) == item['size_bytes'], 'Archive size changed')
                prefix = next(archived.iter_bytes(), b"")[:4]
                require(prefix == b'PK\x03\x04', 'Archive is not APK bytes')
            # A fresh active pointer check precedes each mutation.
            now_active, now_releases = current()
            require(now_active['fsm_key'] == current_key and item['key'] != current_key, 'Retention invariant failed')
            if not args.apply:
                continue
            entry = {**state["entries"].get(item["key"], {}), **item, "status": "prepared"}
            state["entries"][item["key"]] = entry
            atomic_json(args.journal, state)
            file_id = item.get("drive_file_id")
            require(file_id, 'No physical storage identity; preserve for review')
            metadata = drive._send("GET", f"{FILES_URL}/{file_id}", params={"fields": "id,appProperties,size"})
            require(metadata.status_code in (200, 404), 'Cannot verify physical identity')
            existed = metadata.status_code == 200
            entry.setdefault("physical_existed_before", existed)
            atomic_json(args.journal, state)
            if existed:
                # No invented default hash/size: legacy evidence is explicit.
                entry["physical_identity_evidence"] = drive_identity_evidence(item, metadata.json())
                current_index_row = next((r for r in index() if r["key"] == item["key"]), None)
                if current_index_row is not None:
                    require(current_index_row["drive_file_id"] == file_id and current_index_row["checksum_sha256"] == item["checksum_sha256"], "Owning index identity changed")
                atomic_json(args.journal, state)
            for release in now_releases:
                if release["fsm_key"] == item["key"]:
                    require(not release['is_active'], 'Retention invariant failed')
                    api("/admin/downloads/android/"+release["release_id"], "DELETE")
            # Old metadata-only deletions left publisher aliases: use the same
            # owning FSM namespace, then verify physical deletion independently.
            deleted = local.delete(fsm_url+"/annotations/media/"+item["key"], headers=fsm_auth)
            require(deleted.status_code in (200, 404), 'FSM alias deletion not acknowledged')
            require(not any((row['key'] == item['key'] for row in index())), 'Retention invariant failed')
            if refs(file_id) == 0:
                # FSM's best-effort Drive deletion can fail after index commit.
                # Only this journaled, archived, now-unreferenced owned blob is retried.
                drive.delete(file_id)
                absent = drive._send("GET", f"{FILES_URL}/{file_id}", params={"fields": "id"})
                require(absent.status_code == 404, 'Physical Drive file remains; retain retry journal')
                entry["physical_deletion_verified"] = True
                if entry["physical_existed_before"]:
                    summary["physical_drive_deletes"].append({"sha256": item["checksum_sha256"], "size_bytes": item["size_bytes"], "archive_tag": proof["tag"], "physical_identity_hash": hashlib.sha256(file_id.encode()).hexdigest()})
            else:
                summary["shared_blobs_preserved"].append(item["checksum_sha256"])
            summary["removed_aliases"].append({"sha256": item["checksum_sha256"], "size_bytes": item["size_bytes"], "archive_tag": proof["tag"]})
            entry["status"] = "complete"
            atomic_json(args.journal, state)
            print("Removed archived old APK", proof["tag"], item["checksum_sha256"], flush=True)
        require(current()[0]['fsm_key'] == current_key, 'Retention invariant failed')
        if args.apply and eligible:
            summary["current_after"] = verify_current_download()
        summary["physical_deleted_bytes"] = sum(item["size_bytes"] for item in summary["physical_drive_deletes"])
        summary["physical_deleted_unique_files"] = len({item["physical_identity_hash"] for item in summary["physical_drive_deletes"]})
        summary["remaining_apk_aliases"] = sum(1 for item in index() if item["filename"].lower().endswith(".apk"))
        summary["current_pointer_preserved"] = True
        args.receipt.parent.mkdir(parents=True, exist_ok=True)
        args.receipt.write_text(json.dumps(summary, indent=2)+"\n")
        print(json.dumps({key: value for key,value in summary.items() if key not in ("removed_aliases", "physical_drive_deletes", "unmatched_preserved")}), flush=True)

if __name__ == "__main__":
    main()
