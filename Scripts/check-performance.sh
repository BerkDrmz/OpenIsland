#!/usr/bin/env bash
# Servis ve görünüm denetimleri. Derlemeler yan yana (en çok 4), denetimler sırayla çalışır: bazıları süre ölçer.
set -uo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/openisland-performance-check.XXXXXX")"
trap 'rm -rf "$CHECK_DIR"' EXIT
SWIFT_FLAGS=(-swift-version 6 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$CHECK_DIR/cache")
LINK=(-I "$CHECK_DIR" -L "$CHECK_DIR" -lIslandCore -Xlinker -rpath -Xlinker "$CHECK_DIR")
S=Sources/OpenIsland T=Tools/PerformanceChecks
swiftc "${SWIFT_FLAGS[@]}" -emit-library -emit-module -module-name IslandCore Sources/IslandCore/*.swift \
  -o "$CHECK_DIR/libIslandCore.dylib" -emit-module-path "$CHECK_DIR/IslandCore.swiftmodule" || exit 1
sed '/^import IOBluetooth$/d; /^import CoreBluetooth$/d' \
  $S/Features/Events/BluetoothConnectionMonitor.swift > "$CHECK_DIR/BluetoothConnectionMonitor.swift"

CHECKS=()
build() { # ad, kaynaklar…
  local name="$1"; shift
  CHECKS+=("$name")
  while [[ $(jobs -rp | wc -l) -ge 4 ]]; do sleep 0.1; done
  swiftc "${SWIFT_FLAGS[@]}" -parse-as-library "${LINK[@]}" "$@" -o "$CHECK_DIR/$name" 2> "$CHECK_DIR/$name.log" &
}
swiftc "${SWIFT_FLAGS[@]}" $T/ProgressPublisher.swift -o "$CHECK_DIR/progress-publisher" || exit 1
build performance $S/Features/Events/{TransferMonitor,NetworkMonitor}.swift $S/Island/IslandViewModel.swift $T/Main.swift
build haptics $S/UI/IslandDesign.swift $S/Island/IslandViewModel.swift $T/HapticsCheck.swift
build hover-exit $S/UI/IslandDesign.swift $S/Island/IslandViewModel.swift $S/System/Preferences.swift \
  $S/Window/NotchPanel.swift $S/UI/PanelStage.swift $T/HoverExitCheck.swift
build adapter $S/Features/Media/{NowPlaying,MediaRemoteAdapterSource}.swift $T/AdapterCheck.swift
build bluetooth "$CHECK_DIR/BluetoothConnectionMonitor.swift" $T/BluetoothCheck.swift
build waveform $S/UI/{IslandDesign,WaveformView}.swift $T/WaveformCheck.swift
build marquee $S/UI/MarqueeView.swift $T/MarqueeCheck.swift
build time-progress $S/UI/TimeProgressView.swift $T/TimeProgressCheck.swift
build canvas $S/UI/{IslandDesign,IslandShape}.swift $T/CanvasCheck.swift
build reminders $S/Features/Focus/{EventStoreProvider,RemindersService}.swift $T/RemindersCheck.swift
build reminders-fetch $S/Features/Focus/RemindersService.swift $T/RemindersFetchCheck.swift
build reminders-snapshot $S/Features/Focus/RemindersService.swift $T/RemindersSnapshotCheck.swift
build permissions $S/System/PermissionsCenter.swift $T/PermissionsCheck.swift
build clipboard $S/Features/Clipboard/{ClipboardHistory,PasteAccess}.swift $T/ClipboardCheck.swift
build media-artwork $S/Features/Media/{NowPlaying,MediaController}.swift $T/MediaArtworkCheck.swift
build calendar $S/Features/Focus/{EventStoreProvider,CalendarService}.swift $T/CalendarCheck.swift
build camera $S/UI/IslandDesign.swift $S/Features/Mirror/CameraMirror.swift $T/CameraCheck.swift
build preferences $S/System/Preferences.swift $T/PreferencesCheck.swift
build scripted-player $S/Features/Media/{NowPlaying,ScriptedPlayerSource}.swift $T/ScriptedPlayerCheck.swift
build panel-stage $S/System/Preferences.swift $S/UI/{IslandDesign,PanelStage}.swift $T/PanelStageCheck.swift
build shortcuts $S/Features/Notes/NotesStore.swift $S/Features/Clipboard/PasteAccess.swift $T/ShortcutsCheck.swift
build updates $S/System/Preferences.swift $S/Features/Updates/UpdateChecker.swift $T/UpdateCheck.swift
wait

FAILED=()
for name in "${CHECKS[@]}"; do
  if [[ ! -x "$CHECK_DIR/$name" ]]; then
    grep -E 'error|warning' "$CHECK_DIR/$name.log" | head -8
    FAILED+=("$name (derlenmedi)"); continue
  fi
  arguments=(); [[ $name == performance ]] && arguments=("$CHECK_DIR/progress-publisher")
  "$CHECK_DIR/$name" ${arguments[@]+"${arguments[@]}"} || FAILED+=("$name")
done
for name in ResourceProbeCheck TabBenchmarkReportCheck ProcessMatrixProbeCheck; do
  python3 $T/$name.py || FAILED+=("$name")
done
if [[ ${#FAILED[@]} -gt 0 ]]; then printf 'BAŞARISIZ: %s\n' "${FAILED[@]}"; exit 1; fi
echo "✅ ${#CHECKS[@]} denetim geçti"
