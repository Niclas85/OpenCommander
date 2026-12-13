#!/usr/bin/env python3
"""Read-only audit of a portable package, without extracting or running it."""
import argparse
import hashlib
import json
import re
from pathlib import Path, PurePosixPath
import sys
import tarfile


def audit_sources(archive, members, errors, require_manifest, expected_commit):
    manifest_name = 'opencommander/SOURCE-REVISION.json'
    prefix = 'opencommander/source/'
    manifests = [member for member in members if member.name == manifest_name]
    if not manifests and not (require_manifest or expected_commit):
        return None
    if len(manifests) != 1 or not manifests[0].isfile() or manifests[0].size > 1024 * 1024:
        errors.append('Expected one regular source revision manifest')
        return None
    raw = archive.extractfile(manifests[0]).read()
    try:
        manifest = json.loads(raw)
        commit, matches, digests = (manifest[key] for key in ('commit', 'matches_commit', 'files'))
        if ((commit is not None and not re.fullmatch(r'[0-9a-f]{40}|[0-9a-f]{64}', commit)) or
                type(matches) is not bool or matches and commit is None or
                not isinstance(digests, dict) or not digests or
                not all(isinstance(value, str) and re.fullmatch(r'[0-9a-f]{64}', value) for value in digests.values())):
            raise ValueError
    except (KeyError, TypeError, ValueError, RecursionError):
        errors.append('Invalid source revision manifest')
        return None
    if expected_commit and (not matches or commit != expected_commit):
        errors.append('Bundled sources do not match the expected Git commit')
    sources = {}
    for member in members:
        if not member.name.startswith(prefix) or member.isdir():
            continue
        relative = member.name.removeprefix(prefix)
        if not member.isfile() or relative in sources:
            errors.append(f'Expected one regular bundled source: {relative}')
            continue
        sources[relative] = member
    for relative in sorted(sources.keys() - digests.keys()):
        errors.append(f'Unexpected bundled source: {relative}')
    for relative in sorted(digests.keys() - sources.keys()):
        errors.append(f'Missing bundled source: {relative}')
    # Read in archive order to avoid repeatedly rewinding the gzip stream.
    for relative, member in sources.items():
        if relative not in digests:
            continue
        digest = hashlib.sha256()
        with archive.extractfile(member) as stream:
            while block := stream.read(1024 * 1024):
                digest.update(block)
        if digest.hexdigest() != digests[relative]:
            errors.append(f'Bundled source differs from manifest: {relative}')
    return dict(commit=commit, matches_commit=matches, files=len(digests), sha256=hashlib.sha256(raw).hexdigest())


parser=argparse.ArgumentParser()
parser.add_argument('archive',type=Path)
parser.add_argument('--require-publisher-google',action='store_true')
parser.add_argument('--require-publisher',choices=('google','onedrive','dropbox'),action='append',default=[])
parser.add_argument('--acceptance-from', type=Path, metavar='DOCS',
                    help='Compare the bundled acceptance matrices with the source docs directory')
parser.add_argument('--require-source-manifest', action='store_true', help='Require a checked source revision manifest')
parser.add_argument('--expect-commit', help='Require the staged application sources to match this Git commit')
args=parser.parse_args()
sha=hashlib.sha256()
with args.archive.open('rb') as stream:
    while block:=stream.read(1024*1024):sha.update(block)
errors=[];publisher={'google':False,'onedrive':False,'dropbox':False}
required={'opencommander/opencommander','opencommander/LICENSE','opencommander/README.md','opencommander/THIRD-PARTY.md','opencommander/install-local.sh'}
with tarfile.open(args.archive,'r:gz') as archive:
    members=archive.getmembers();names={m.name for m in members}
    for member in members:
        path=PurePosixPath(member.name)
        if path.is_absolute() or '..' in path.parts or not path.parts or path.parts[0]!='opencommander':
            errors.append('Unsafe package path')
        if path.name in {'rclone.conf','transfers.sqlite3','transfers.sqlite3-wal','transfers.sqlite3-shm','keystore.properties'} or path.suffix in {'.jks','.p12','.p8'}:
            errors.append('Private runtime/signing data in package')
        if member.islnk() or member.issym():
            link=PurePosixPath(member.linkname)
            # Relative runtime library links may contain '..'; validate lexically.
            parts=list(path.parent.parts) if member.issym() else []
            if link.is_absolute():errors.append('Absolute package link');continue
            escaped=False
            for part in link.parts:
                if part=='..':
                    if parts:parts.pop()
                    else:escaped=True
                elif part!='.':parts.append(part)
            if escaped or not parts or parts[0]!='opencommander':errors.append('Escaping package link')
        provider=next((kind for kind in publisher if path.name==kind+'-oauth.json'),None)
        if provider:
            if member.size>16384 or not member.isfile():errors.append('Invalid publisher client');continue
            try:
                data=json.load(archive.extractfile(member))
                if provider=='google':
                    valid=(isinstance(data,dict) and set(data)=={'client_id','client_secret'} and
                           all(isinstance(data[k],str) and data[k] for k in data) and
                           bool(re.fullmatch(r'[A-Za-z0-9._-]+\.apps\.googleusercontent\.com',data['client_id'])) and
                           len(data['client_secret'])<=1024 and not any(ord(c)<32 for c in data['client_secret']))
                else:
                    pattern=r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}' if provider=='onedrive' else r'[A-Za-z0-9]{10,64}'
                    valid=(isinstance(data,dict) and set(data)=={'client_id','flow'} and data['flow']=='pkce' and
                           isinstance(data['client_id'],str) and bool(re.fullmatch(pattern,data['client_id'])))
            except (ValueError,TypeError):valid=False
            if not valid:errors.append('Invalid publisher client')
            if valid and member.name=='opencommander/_internal/opencommander/assets/'+provider+'-oauth.json':
                publisher[provider]=True
    for name in required-names:errors.append('Missing required distribution component: '+name)
    if args.acceptance_from:
        for filename in ('linux-abnahmefaelle.csv', 'linux-mac-regressions-nachtest.csv'):
            name = f'opencommander/docs/testplan/{filename}'
            candidates = [member for member in members if member.name == name]
            if len(candidates) != 1 or not candidates[0].isfile():
                errors.append(f'Expected one regular acceptance matrix: {name}')
                continue
            try:
                expected = (args.acceptance_from / filename).read_bytes()
            except OSError:
                errors.append(f'Source acceptance matrix unavailable: {filename}')
                continue
            if candidates[0].size != len(expected) or archive.extractfile(candidates[0]).read() != expected:
                errors.append(f'Acceptance matrix differs from source: {filename}')
    executable=archive.getmember('opencommander/opencommander') if 'opencommander/opencommander' in names else None
    if executable and not executable.mode&0o111:errors.append('Application not executable')
    source = audit_sources(archive, members, errors, args.require_source_manifest, args.expect_commit)
if args.require_publisher_google and not publisher['google']:errors.append('Publisher Google Desktop client missing; public Google sign-in not ready')
for kind in args.require_publisher:
    if not publisher[kind]:errors.append('Publisher '+kind+' application missing; registration not bundled')
print(json.dumps({'archive':args.archive.name,'sha256':sha.hexdigest(),'publisher_google_configured':publisher['google'],'publisher_clients':publisher,'source':source,'errors':errors},indent=2))
raise SystemExit(bool(errors))
