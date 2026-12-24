#!/usr/bin/env python3
"""Run actual-source visibility and worker-cancellation contracts without the app.

No real reminders, camera, audio capture, or user data. The Nook
contract compiles the actual panel's lifecycle/layout with service spies, not its
widgets. Storage checks compile the actual SystemMonitor with injected fake I/O.
The cleanup check briefly shows its window and uses a throwaway home folder.
An opt-in metadata benchmark compares real read-only volume metadata separately.
"""
from pathlib import Path
import argparse, os, platform, subprocess, tempfile, time
ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument('--metadata-bench', action='store_true')
args = parser.parse_args()
def run(command):
    subprocess.run([str(x) for x in command], cwd=ROOT, check=True)
with tempfile.TemporaryDirectory(prefix='openisland-efficiency-') as temp:
    out = Path(temp)
    flags = ['swiftc', '-swift-version', '6', '-O', '-target', platform.machine()+'-apple-macosx14.0', '-parse-as-library']
    run(flags + ['-emit-library', '-static', '-emit-module', '-module-name', 'IslandCore',
                 *sorted((ROOT/'Sources/IslandCore').glob('*.swift')), '-o', out/'libIslandCore.a',
                 '-emit-module-path', out/'IslandCore.swiftmodule'])
    source = (ROOT/'App/Sources/Panels/NookPanelView.swift').read_text()
    assert source.count('// MARK: - Medya') == 1
    (out/'NookActual.swift').write_text(source.split('// MARK: - Medya')[0])
    linking = ['-I',out,'-L',out,'-lIslandCore']
    run(flags+linking+[out/'NookActual.swift',ROOT/'App/Tests/NookVisibilitySupport.swift','-o',out/'nook-check'])
    run([out/'nook-check'])
    system = ROOT/'Sources/OpenIsland/Features/System'
    run(flags+linking+[system/(n+'.swift') for n in ['PrivateAPIGuard','SystemSensors','PrivateControls','StorageVolumes','SystemMonitor']]
        +[ROOT/'App/Tests/StorageLifecycleCheck.swift','-o',out/'storage-check'])
    run([out/'storage-check'])
    home = out/'openisland-cleanup-home'
    old = time.time() - 5*86400
    for i in range(18000):
        folder = home/'.npm/_cacache/content-v2/sha512'/f'{i%256:02x}'/f'{i//256:02x}'
        folder.mkdir(parents=True, exist_ok=True)
        (folder/(f'{i:060x}'*2)).write_text('x')
        os.utime(folder/(f'{i:060x}'*2), (old, old))
    run(flags+[system/'StorageCleanup.swift',system/'StorageCleanupWindow.swift',ROOT/'App/Tests/StorageCleanupCheck.swift','-o',out/'cleanup-check'])
    run(['env',f'CFFIXED_USER_HOME={home}',out/'cleanup-check'])
    kit = (ROOT/'App/Sources/Panels/PanelKit.swift').read_text()
    (out/'ObserverActual.swift').write_text('import Foundation\n' + kit[kit.index('@MainActor\nfinal class Observer'):kit.index('/// Tam saniye')])
    run(flags+[out/'ObserverActual.swift',ROOT/'App/Tests/ObserverLifecycleCheck.swift','-o',out/'observer-check'])
    run([out/'observer-check'])
    if args.metadata_bench:
        old = subprocess.check_output(['git','show','64f06a933064731e36adeb526ee7fc9296eb47d7:Sources/OpenIsland/Features/System/StorageVolumes.swift'],cwd=ROOT,text=True)
        (out/'StorageBaseline.swift').write_text(old.replace('struct StorageVolume:','struct BaselineStorageVolume:'))
        run(flags+[out/'StorageBaseline.swift',system/'StorageVolumes.swift',ROOT/'App/Tests/StorageMetadataBench.swift','-o',out/'metadata-bench'])
        run([out/'metadata-bench'])
