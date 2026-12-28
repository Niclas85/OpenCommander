#!/usr/bin/python3
"""Small host Secret Service / SSH askpass bridge. Never log credentials."""
import json
import os
import sys

if os.environ.get('OPENCOMMANDER_ASKPASS') == '1':
    sys.stdout.write(os.environ.get('OPENCOMMANDER_KEY_PASSPHRASE', '') + '\n')
    sys.exit(0)

try:
    import gi
    gi.require_version('Secret', '1')
    from gi.repository import Secret
    request = json.load(sys.stdin)
    cloud = request['profile'].startswith('cloud-oc_')
    schema = Secret.Schema.new('org.opencommander.Cloud' if cloud else 'org.opencommander.Server', Secret.SchemaFlags.NONE,
                               {'profile': Secret.SchemaAttributeType.STRING,
                                'state': Secret.SchemaAttributeType.STRING})
    attributes = {'profile': request['profile'], 'state': request['state']}
    action = request['action']
    if action == 'store':
        if not Secret.password_store_sync(schema, attributes, Secret.COLLECTION_DEFAULT,
                                          'OpenCommander cloud login' if cloud else 'OpenCommander server login',
                                          request['secret'], None):
            raise RuntimeError()
        result = True
    elif action == 'clear':
        result = Secret.password_clear_sync(schema, attributes, None)
    elif action == 'desktop_webdav':
        network = request['network']
        if (set(network) != {'server', 'user', 'protocol', 'port', 'authtype', 'object'}
                or network['server'] not in ('webdav.pcloud.com', 'ewebdav.pcloud.com')
                or network['protocol'] != 'http' or network['port'] != '443'
                or network['authtype'] != 'basic' or not network['user'] or not network['object']):
            raise ValueError()
        service = Secret.Service.get_sync(Secret.ServiceFlags.OPEN_SESSION, None)
        items = service.search_sync(Secret.get_schema(Secret.SchemaType.COMPAT_NETWORK),
                                    network, Secret.SearchFlags.ALL, None)
        result = None
        if len(items) == 1 and not items[0].get_locked() and items[0].load_secret_sync(None):
            result = items[0].get_secret().get_text()
    elif action == 'lookup':
        result = Secret.password_lookup_sync(schema, attributes, None)
    else:
        raise ValueError()
    print(json.dumps({'result': result}))
except Exception:
    print(json.dumps({'error': 'Linux-Schlüsselbund nicht verfügbar oder gesperrt / Keyring unavailable or locked'}))
    sys.exit(1)
