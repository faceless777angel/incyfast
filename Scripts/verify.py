#!/usr/bin/env python3
import sys, plistlib, zipfile, subprocess, os
from pathlib import Path

def check(ok, label):
    if not ok:
        raise ValueError(label)

def validate():
    root=Path(__file__).resolve().parents[1]
    a=plistlib.loads((root/'App-Info.plist').read_bytes())
    t=plistlib.loads((root/'Tunnel-Info.plist').read_bytes())
    ne='com.apple.developer.networking.networkextension'
    for target in ['App','Tunnel']:
        ent=plistlib.loads((root/(target+'.entitlements')).read_bytes())
        check(ent[ne]==['packet-tunnel-provider'],'capability')
    check(t['NSExtension']['NSExtensionPointIdentifier']=='com.apple.networkextension.packet-tunnel','point')
    check(t['NSExtension']['NSExtensionPrincipalClass'].endswith('.PacketTunnelProvider'),'class')
    check(a['CFBundleVersion']==t['CFBundleVersion'],'version')
    for name in ['Core/pipe.go','Core/main.go','App/Veya.swift','App/Session.swift','App/Import.swift',
                 'Shared/Profiles.swift','Tunnel/Bridge.h','Tunnel/PacketTunnelProvider.swift']:
        check((root/name).stat().st_size>0,name)
    print('OK: package metadata, source files and capabilities')
    if len(sys.argv)==1: return
    with zipfile.ZipFile(sys.argv[1]) as ipa:
        check(ipa.testzip() is None,'archive integrity')
        app='Payload/Veya.app/'
        ext=app+'PlugIns/Tunnel.appex/'
        host=plistlib.loads(ipa.read(app+'Info.plist'))
        plug=plistlib.loads(ipa.read(ext+'Info.plist'))
        check(plug['CFBundleIdentifier']==host['CFBundleIdentifier']+'.Tunnel','bundle identifiers')
        check(plug['NSExtension']['NSExtensionPrincipalClass']=='Tunnel.PacketTunnelProvider','extension class')
        check(app+'Licenses.txt' in ipa.namelist(),'licenses')
        for info,base in [(host,app),(plug,ext)]:
            check(float('.'.join(info['MinimumOSVersion'].split('.')[:2]))<=16.0,'deployment target')
            name=base+info['CFBundleExecutable']
            check(ipa.read(name)[:4]==bytes.fromhex("cffaedfe"),'64-bit Mach-O')
            check(ipa.getinfo(name).external_attr>>16 & 0o111,'executable permissions')
            print(name,ipa.getinfo(name).file_size,'bytes')
        check(not any(s.endswith(('.a','.go','.swift','.p12','.key')) for s in ipa.namelist()),'unexpected bundle files')
        print('OK: iPhone app and embedded Packet Tunnel')
if __name__=='__main__': validate()
