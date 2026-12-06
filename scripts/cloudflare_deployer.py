"""Standalone Cloudflare Pages deployer for Annotations Web."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import mimetypes
import os
import subprocess
import time
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

API_BASE = "https://api.cloudflare.com/client/v4"


def _load_cloudflare_env() -> None:
    env_override = os.environ.get("CLOUDFLARE_ENV_FILE")
    env_file = (
        Path(env_override)
        if env_override
        else Path.home() / ".config" / "cloudflare" / "env"
    )
    if not env_file.is_file():
        return
    for raw_line in env_file.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.removeprefix("export ").strip()
        value = value.strip().strip("'\"")
        if key:
            os.environ.setdefault(key, value)


def _credentials() -> tuple[str, str, str]:
    _load_cloudflare_env()
    return (
        os.environ["CLOUDFLARE_ACCOUNT_ID"],
        os.environ["CLOUDFLARE_EMAIL"],
        os.environ["CLOUDFLARE_API_KEY"],
    )


def _cf_request(
    method: str,
    endpoint: str,
    data: dict | list | bytes | str | None = None,
    *,
    headers: dict[str, str] | None = None,
    timeout: int = 30,
) -> dict:
    _, email, api_key = _credentials()
    req_headers = headers or {
        "X-Auth-Email": email,
        "X-Auth-Key": api_key,
        "Content-Type": "application/json",
    }
    body: bytes | None = None
    if data is not None:
        if isinstance(data, (dict, list)):
            body = json.dumps(data).encode("utf-8")
        elif isinstance(data, bytes):
            body = data
        else:
            body = data.encode("utf-8")
    request = Request(f"{API_BASE}{endpoint}", data=body, headers=req_headers, method=method)
    try:
        with urlopen(request, timeout=timeout) as response:
            raw = response.read()
    except HTTPError as exc:
        raise RuntimeError(f"Cloudflare API request failed: {method} {endpoint} (HTTP {exc.code})") from None
    result = json.loads(raw.decode("utf-8")) if raw else {}
    if isinstance(result, dict) and result.get("success") is False:
        raise RuntimeError(f"Cloudflare API request failed: {method} {endpoint}")
    return result


def _ensure_pages_dns(project_name: str, custom_domain: str, *, proxied: bool) -> None:
    if "." not in custom_domain:
        raise RuntimeError(f"Custom domain is not a DNS name: {custom_domain}")

    zone_name = custom_domain.split(".", 1)[1]
    zones = _cf_request("GET", f"/zones?name={zone_name}&status=active")["result"]
    if not zones:
        raise RuntimeError(f"Cloudflare zone not found for {custom_domain}")
    zone_id = zones[0]["id"]
    target = f"{project_name}.pages.dev"
    records = _cf_request(
        "GET", f"/zones/{zone_id}/dns_records?name={custom_domain}"
    )["result"]
    payload = {
        "type": "CNAME",
        "name": custom_domain,
        "content": target,
        "ttl": 1,
        "proxied": proxied,
    }
    if records:
        record = records[0]
        if (
            record.get("type") != "CNAME"
            or record.get("content") != target
            or bool(record.get("proxied")) != proxied
        ):
            _cf_request("PUT", f"/zones/{zone_id}/dns_records/{record['id']}", payload)
    else:
        _cf_request("POST", f"/zones/{zone_id}/dns_records", payload)
    print(f"DNS ensured: {custom_domain} -> {target} (proxied={proxied})")


def _wait_for_pages_domain(project_name: str, custom_domain: str, timeout: int = 90) -> bool:
    account_id, _, _ = _credentials()
    endpoint = f"/accounts/{account_id}/pages/projects/{project_name}/domains"
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        domains = _cf_request("GET", endpoint)["result"]
        match = next((d for d in domains if d.get("name") == custom_domain), None)
        if match and match.get("status") == "active":
            return True
        time.sleep(5)
    return False


def _git_commit_hash(build_path: Path) -> str:
    for parent in (build_path, *build_path.parents):
        if (parent / ".git").exists():
            try:
                return subprocess.check_output(
                    ["git", "rev-parse", "HEAD"], cwd=parent, text=True
                ).strip()
            except Exception:
                break
    return "production-build"


def deploy_pages_project(
    project_name: str,
    build_dir: str | Path,
    custom_domain: str | None = None,
    branch: str = "main",
    timestamp_str: str | None = None,
) -> None:
    account_id, email, api_key = _credentials()
    build_path = Path(build_dir)
    if not build_path.exists():
        raise RuntimeError(f"Build dir not found: {build_dir}")

    if custom_domain:
        # Pages verifies its certificate against an unproxied CNAME first.
        _ensure_pages_dns(project_name, custom_domain, proxied=False)

    try:
        _cf_request("GET", f"/accounts/{account_id}/pages/projects/{project_name}")
        print(f"Project '{project_name}' exists.")
    except Exception:
        print(f"Creating project '{project_name}' (production branch: {branch})...")
        _cf_request(
            "POST",
            f"/accounts/{account_id}/pages/projects",
            {"name": project_name, "production_branch": branch},
        )
        print(f"Project '{project_name}' created.")

    tok_res = _cf_request("GET", f"/accounts/{account_id}/pages/projects/{project_name}/upload-token")
    jwt = tok_res["result"]["jwt"]
    jwt_headers = {"Authorization": f"Bearer {jwt}", "Content-Type": "application/json"}

    files = []
    manifest = {}
    for p in sorted(build_path.rglob("*")):
        if not p.is_file() or p.name == "_worker.js":
            continue
        rel = p.relative_to(build_path).as_posix()
        manifest_path = f"/{rel}" if not rel.startswith("/") else rel
        data = p.read_bytes()
        digest = hashlib.md5(data).hexdigest()
        mime, _ = mimetypes.guess_type(p.name)
        files.append(
            {
                "path": manifest_path,
                "hash": digest,
                "content_type": mime or "application/octet-stream",
                "base64": base64.b64encode(data).decode("ascii"),
                "size": len(data),
            }
        )
        manifest[manifest_path] = digest

    print(f"Total build files: {len(files)}")

    hashes = list({f["hash"] for f in files})
    missing_res = _cf_request(
        "POST", "/pages/assets/check-missing", {"hashes": hashes}, headers=jwt_headers
    )
    missing = set(missing_res.get("result", []))
    print(f"Missing hashes to upload: {len(missing)}")

    if missing:
        batches = []
        cur_batch = []
        cur_bytes = 0
        max_bytes = 7_000_000
        max_files = 50
        for f in files:
            if f["hash"] not in missing:
                continue
            if cur_batch and (len(cur_batch) >= max_files or cur_bytes + f["size"] > max_bytes):
                batches.append(cur_batch)
                cur_batch = []
                cur_bytes = 0
            cur_batch.append(
                {
                    "base64": True,
                    "key": f["hash"],
                    "metadata": {"contentType": f["content_type"]},
                    "value": f["base64"],
                }
            )
            cur_bytes += f["size"]
        if cur_batch:
            batches.append(cur_batch)

        print(f"Uploading in {len(batches)} batches...")
        for i, batch in enumerate(batches, 1):
            _cf_request("POST", "/pages/assets/upload", batch, headers=jwt_headers)
            print(f" - Uploaded batch {i}/{len(batches)}")

    _cf_request("POST", "/pages/assets/upsert-hashes", {"hashes": hashes}, headers=jwt_headers)

    boundary = "----CloudflarePagesDeploymentBoundary"
    form_data = bytearray()

    def add_field(name: str, value: str) -> None:
        form_data.extend(
            f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode(
                "utf-8"
            )
        )

    add_field("branch", branch)
    add_field("commit_dirty", "false")
    add_field("commit_hash", _git_commit_hash(build_path))
    add_field("commit_message", f"Deploy {project_name} - {timestamp_str or ''}")
    add_field("manifest", json.dumps(manifest, separators=(",", ":")))

    worker = build_path / "_worker.js"
    if worker.exists():
        form_data.extend(
            f'--{boundary}\r\nContent-Disposition: form-data; name="_worker.js"; filename="_worker.js"\r\nContent-Type: application/javascript+module\r\n\r\n'.encode(
                "utf-8"
            )
        )
        form_data.extend(worker.read_bytes())
        form_data.extend(b"\r\n")
    form_data.extend(f"--{boundary}--\r\n".encode("utf-8"))

    dep = _cf_request(
        "POST",
        f"/accounts/{account_id}/pages/projects/{project_name}/deployments",
        bytes(form_data),
        headers={
            "X-Auth-Email": email,
            "X-Auth-Key": api_key,
            "Content-Type": f"multipart/form-data; boundary={boundary}",
        },
        timeout=60,
    )
    dep_id = dep["result"]["id"]
    dep_url = dep["result"]["url"]
    print(f"Deployment created: {dep_id} -> {dep_url}")

    deployed = False
    for _ in range(30):
        try:
            state = _cf_request(
                "GET", f"/accounts/{account_id}/pages/projects/{project_name}/deployments/{dep_id}"
            )
            stage = state["result"]["latest_stage"]
            status = stage["status"]
            print(f"Deploy status: {stage['name']} -> {status}")
            if status == "success":
                deployed = True
                break
            if status == "failure":
                raise RuntimeError(f"Deployment failed at stage {stage['name']}")
        except RuntimeError as exc:
            if "(HTTP 404)" in str(exc):
                print("Deploy status: initializing (404)...")
            else:
                raise
        time.sleep(2)

    if not deployed:
        raise RuntimeError("Deployment did not reach success before the timeout")

    if custom_domain:
        domains = _cf_request("GET", f"/accounts/{account_id}/pages/projects/{project_name}/domains")["result"]
        existing_domains = [d.get("name") for d in domains]
        if custom_domain not in existing_domains:
            print(f"Attaching custom domain '{custom_domain}' to {project_name}...")
            _cf_request(
                "POST",
                f"/accounts/{account_id}/pages/projects/{project_name}/domains",
                {"name": custom_domain},
            )
            print(f"Attached custom domain '{custom_domain}'.")
        else:
            print(f"Custom domain '{custom_domain}' already attached.")

        if _wait_for_pages_domain(project_name, custom_domain):
            _ensure_pages_dns(project_name, custom_domain, proxied=True)
        else:
            raise RuntimeError(f"Cloudflare Pages custom domain did not become active: {custom_domain}")

    print(f"Successfully deployed {project_name} to {dep_url}")
    if custom_domain:
        print(f"Live at: https://{custom_domain}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Deploy build/web to Cloudflare Pages.")
    parser.add_argument("project_name", help="Cloudflare Pages project name")
    parser.add_argument("build_dir", help="Path to built web directory")
    parser.add_argument("--domain", default=None, help="Optional custom domain")
    parser.add_argument("--branch", default="main", help="Deployment branch")
    parser.add_argument("--timestamp", default=None, help="Deployment timestamp string")
    args = parser.parse_args(argv)
    deploy_pages_project(
        args.project_name,
        args.build_dir,
        custom_domain=args.domain,
        branch=args.branch,
        timestamp_str=args.timestamp,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
