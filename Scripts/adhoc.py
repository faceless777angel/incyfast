"""Embed the two public Packet Tunnel entitlement sets in a local test build.
This does not provision an Apple Developer identity or grant system permission.
"""
from pathlib import Path
import tempfile, subprocess, sys, plistlib, struct


def signed_entitlements(executable):
    """Read the embedded plist in a thin arm64 binary, independent of codesign's display format."""
    data = executable.read_bytes()
    magic, arch, _, _, commands = struct.unpack_from('<5I', data)
    if magic != 0xfeedfacf or arch != 0x100000c:
        raise ValueError('Expected a 64-bit arm64 executable')
    offset = 32
    for _ in range(commands):
        cmd, length = struct.unpack_from('<II', data, offset)
        if cmd == 0x1d:  # LC_CODE_SIGNATURE
            start, size = struct.unpack_from('<II', data, offset + 8)
            signature = data[start:start + size]
            break
        offset += length
    else:
        raise ValueError('No code signature in ' + str(executable))
    magic, size, count = struct.unpack_from('>3I', signature)
    if magic != 0xfade0cc0 or size > len(signature):
        raise ValueError('Invalid signature container')
    slots = {}
    for i in range(count):
        slot, start = struct.unpack_from('>II', signature, 12 + i * 8)
        magic, length = struct.unpack_from('>II', signature, start)
        if length < 8 or start + length > size:
            raise ValueError('Invalid signature slot')
        slots[slot] = (magic, signature[start + 8:start + length])
    for slot, expected in [(5, 0xfade7171), (7, 0xfade7172)]:
        if slot not in slots or slots[slot][0] != expected or not slots[slot][1]:
            raise ValueError('Missing signed entitlement slot ' + str(slot))
    return plistlib.loads(slots[5][1])


project = Path(__file__).resolve().parents[1]
application = Path(sys.argv[1]).resolve()
extension = application / 'PlugIns' / 'Tunnel.appex'
local_team = 'VEYADEV001'
key = 'com.apple.developer.networking.networkextension'
with tempfile.TemporaryDirectory() as work:
    for label, bundle in [('Tunnel',extension), ('App',application)]:
        info = plistlib.loads((bundle/'Info.plist').read_bytes())
        identifier = info['CFBundleIdentifier']
        caps = plistlib.loads((project/(label+'.entitlements')).read_bytes())
        assert caps == {key:['packet-tunnel-provider']}
        caps['application-identifier'] = local_team + '.' + identifier
        caps['com.apple.developer.team-identifier'] = local_team
        path = Path(work)/(label+'.plist')
        path.write_bytes(plistlib.dumps(caps))
        subprocess.run(['/usr/bin/codesign','--force','--sign','-','--timestamp=none',
                        '--generate-entitlement-der','--entitlements',str(path),str(bundle)],check=True)
        subprocess.run(['/usr/bin/codesign','--verify',str(bundle)],check=True)
        result = signed_entitlements(bundle / info['CFBundleExecutable'])
        if any(result.get(k)!=v for k,v in caps.items()):
            raise RuntimeError('Missing Packet Tunnel entitlements: '+identifier)
        print('PASS • Packet Tunnel declaration in local signature',identifier)
