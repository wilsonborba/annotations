#!/usr/bin/env python3
"""Publish immutable Annotations chart choices using Reports' administrator API.

Dry run is the default. --apply needs REPORTS_SERVICE_API_KEY in the environment
or --env-file pointing at the existing Reports backend .env. No SQL/content
schema writes and no startup population are performed by this tool.
"""
import argparse
import json
import os
from pathlib import Path
import shlex
import urllib.error
import urllib.parse
import urllib.request


def templates():
    return json.loads(Path(__file__).with_name('chart_templates.json').read_text())


def contract(value):
    return dict(kind=value['kind'], visual=value['visual'],
                slots=sorted([dict(s, accepted_types=sorted(s['accepted_types']))
                              for s in value['slots']], key=lambda s: s['slot_name']),
                options=sorted([dict(o, allowed_values=sorted(o.get('allowed_values', []))) for o in value.get('options', [])], key=lambda o:o['option_name']))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base', default='http://127.0.0.1:8109')
    parser.add_argument('--project', required=True)
    parser.add_argument('--env-file', type=Path)
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    key = os.environ.get('REPORTS_SERVICE_API_KEY', '')
    if args.env_file:
        for line in args.env_file.read_text().splitlines():
            if line.startswith('REPORTS_SERVICE_API_KEY='):
                parts = shlex.split(line.split('=', 1)[1])
                key = parts[0] if parts else ''
    if args.apply and not key:
        raise SystemExit('Reports operator key is required for --apply.')
    base = args.base.rstrip('/')
    project = urllib.parse.quote(args.project, safe='')

    def call(method, path, body=None):
        headers = {'User-Agent': 'AsodyaChartTemplateOperator/1.0'}
        if method != 'GET':
            headers['x-reports-service-key'] = key
            headers['Content-Type'] = 'application/json'
        request = urllib.request.Request(base + path, method=method, headers=headers,
                                         data=None if body is None else json.dumps(body).encode())
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            raise RuntimeError(f'Reports administrator API returned HTTP {error.code}.') from None

    discovered = call('GET', f'/projects/{project}/templates?lang=en')
    existing = {(t['template_id'], t['version']): t for t in discovered['templates']}
    for template in templates():
        template_id = template['template_id']
        version = template['version']
        if not isinstance(version, int) or version < 1:
            raise RuntimeError('A positive immutable template version is required.')
        if (template_id, version) in existing:
            old = existing[(template_id, version)]
            if contract(old) != contract(template):
                raise RuntimeError(f'{template_id} conflicts with an immutable published version.')
            print(template_id, f'v{version}', 'already published')
            continue
        if args.apply:
            call('POST', f'/projects/{project}/admin/templates', template)
            call('POST', f'/projects/{project}/admin/templates/{template_id}/versions/{version}/publish', {})
        print(template_id, f'v{version}', 'published' if args.apply else 'would publish')


if __name__ == '__main__':
    main()
