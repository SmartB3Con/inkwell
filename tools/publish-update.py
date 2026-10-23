"""Publishes an Inkwell build to its SideStore source, so SideStore shows an Update button.

The source is the existing GitHub Gist (tools/update-source.json says which). Its URL stays
the same across updates. Each run replaces what's in it with this build: Inkwell.ipa,
the app icon, and source.json (the list SideStore reads).

    python tools/publish-update.py Inkwell.ipa "What's new in this build"

Needs the GitHub CLI logged in with the gist scope (gh auth status).
"""
import datetime
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
CONFIG = os.path.join(HERE, 'update-source.json')
ICON = os.path.join(HERE, '..', 'AppIcon.png')


def run(*args, cwd=None):
    return subprocess.run(args, cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


def app_info(ipa):
    with zipfile.ZipFile(ipa) as archive:
        name = next(n for n in archive.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', n))
        return plistlib.loads(archive.read(name))


def source(info, raw, ipa_url, icon_url, size, notes):
    version = info['CFBundleShortVersionString']
    build = info['CFBundleVersion']
    date = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec='seconds').replace('+00:00', 'Z')
    description = notes or f'Inkwell {version}'
    # SideStore checks these against the app: its usage descriptions, and (none) entitlements.
    privacy = {key: value for key, value in info.items() if key.startswith('NS') and key.endswith('UsageDescription')}
    app = {
        'name': info.get('CFBundleDisplayName', 'Inkwell'),
        'bundleIdentifier': info['CFBundleIdentifier'],
        'developerName': 'Inkwell',
        'subtitle': 'Notes, ink and study time',
        'localizedDescription': 'Your Notability-style notes app.',
        'iconURL': icon_url,
        'tintColor': '4552B8',
        'versions': [{
            'version': version,
            'buildVersion': build,
            'date': date,
            'localizedDescription': description,
            'downloadURL': ipa_url,
            'size': size,
            'minOSVersion': info.get('MinimumOSVersion', '16.0'),
        }],
        # The same, for older SideStore versions.
        'version': version,
        'versionDate': date,
        'versionDescription': description,
        'downloadURL': ipa_url,
        'size': size,
        'appPermissions': {'entitlements': [], 'privacy': privacy},
    }
    return {
        'name': 'Inkwell',
        'identifier': 'com.inkwellnotes.source',
        'sourceURL': raw + '/source.json',
        'iconURL': icon_url,
        'apps': [app],
        'news': [],
    }


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    ipa = sys.argv[1]
    notes = sys.argv[2] if len(sys.argv) > 2 else ''
    with open(CONFIG, encoding='utf-8') as file:
        config = json.load(file)
    gist, owner = config['gist'], config['owner']
    login = run('gh', 'api', 'user', '--jq', '.login')
    if login.lower() != owner.lower():
        sys.exit(f'The source belongs to {owner}, but GitHub is signed in as {login}. No Gist was changed.')
    raw = f'https://gist.githubusercontent.com/{owner}/{gist}/raw'
    info = app_info(ipa)
    if info['CFBundleShortVersionString'] == '3.0':
        sys.exit('This build has no build number (3.0): SideStore could not tell it from older ones.')

    work = tempfile.mkdtemp(prefix='inkwell-source-')
    try:
        run('git', 'init', '-q', work)
        run('git', 'config', 'user.name', 'Inkwell builds', cwd=work)
        run('git', 'config', 'user.email', 'builds@inkwell.invalid', cwd=work)
        # Only configure this temporary checkout; publishing mustn't rewrite global Git settings.
        run('git', 'config', 'credential.https://gist.github.com.helper', '', cwd=work)
        run('git', 'config', '--add', 'credential.https://gist.github.com.helper', '!gh auth git-credential', cwd=work)
        run('git', 'remote', 'add', 'origin', f'https://gist.github.com/{gist}.git', cwd=work)
        heads = run('git', 'ls-remote', '--symref', 'origin', 'HEAD', cwd=work)
        branch = re.search(r'ref: refs/heads/(\S+)\s+HEAD', heads).group(1)
        run('git', 'checkout', '-q', '-b', branch, cwd=work)

        # 1. The app and its icon. 2. The list, pointing at exactly that commit's files (so a
        # cached old list can never hand out a mismatched app). Pushed as fresh history each
        # time, so old builds don't pile up.
        shutil.copyfile(ipa, os.path.join(work, 'Inkwell.ipa'))
        shutil.copyfile(ICON, os.path.join(work, 'icon.png'))
        run('git', 'add', 'Inkwell.ipa', 'icon.png', cwd=work)
        run('git', 'commit', '-q', '-m', 'Inkwell ' + info['CFBundleShortVersionString'], cwd=work)
        files = run('git', 'rev-parse', 'HEAD', cwd=work)
        listing = source(info, raw, f'{raw}/{files}/Inkwell.ipa', f'{raw}/{files}/icon.png',
                         os.path.getsize(ipa), notes)
        with open(os.path.join(work, 'source.json'), 'w', encoding='utf-8', newline='\n') as file:
            json.dump(listing, file, indent=2)
        with open(os.path.join(work, 'README.md'), 'w', encoding='utf-8', newline='\n') as file:
            file.write('Inkwell updates for SideStore. In SideStore: Sources › + › paste\n\n'
                       f'{raw}/source.json\n')
        run('git', 'add', 'source.json', 'README.md', cwd=work)
        run('git', 'commit', '-q', '-m', 'Source for ' + info['CFBundleShortVersionString'], cwd=work)
        run('git', 'push', '-q', '-f', 'origin', branch, cwd=work)
    finally:
        resolved_work = os.path.realpath(work)
        if (os.path.dirname(resolved_work) != os.path.realpath(tempfile.gettempdir())
                or not os.path.basename(resolved_work).startswith('inkwell-source-')):
            raise RuntimeError('Refusing to remove an unexpected publication checkout: ' + resolved_work)
        shutil.rmtree(work, ignore_errors=True)

    print(f'Published Inkwell {info["CFBundleShortVersionString"]} ({info["CFBundleVersion"]}).')
    print(f'SideStore source: {raw}/source.json')


if __name__ == '__main__':
    main()
