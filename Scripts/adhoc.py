"""Embed the two public Packet Tunnel entitlement sets in a local test build.
This does not provision an Apple Developer identity or grant system permission.
"""
from pathlib import Path
import tempfile, subprocess, sys, plistlib

project = Path(__file__).resolve().parents[1]
application = Path(sys.argv[1]).resolve()
extension = application / 'PlugIns' / 'Tunnel.appex'
local_team = 'VEYADEV001'
key = 'com.apple.developer.networking.networkextension'
with tempfile.TemporaryDirectory() as work:
    for label, bundle in [('Tunnel',extension), ('App',application)]:
        identifier = plistlib.loads((bundle/'Info.plist').read_bytes())['CFBundleIdentifier']
        caps = plistlib.loads((project/(label+'.entitlements')).read_bytes())
        assert caps == {key:['packet-tunnel-provider']}
        caps['application-identifier'] = local_team + '.' + identifier
        caps['com.apple.developer.team-identifier'] = local_team
        path = Path(work)/(label+'.plist')
        path.write_bytes(plistlib.dumps(caps))
        subprocess.run(['/usr/bin/codesign','--force','--sign','-','--timestamp=none',
                        '--generate-entitlement-der','--entitlements',str(path),str(bundle)],check=True)
        subprocess.run(['/usr/bin/codesign','--verify',str(bundle)],check=True)
        raw = subprocess.check_output(['/usr/bin/codesign','--display','--entitlements','-',str(bundle)])
        result = plistlib.loads(raw)
        if any(result.get(k)!=v for k,v in caps.items()):
            raise RuntimeError('Missing Packet Tunnel entitlements: '+identifier)
        print('PASS • Packet Tunnel declaration in local signature',identifier)
