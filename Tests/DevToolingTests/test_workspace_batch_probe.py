import importlib.util
from pathlib import Path
import struct
import sys
import unittest
from unittest.mock import Mock, patch


SCRIPTS = Path(__file__).resolve().parents[2] / 'Scripts' / 'static-window-move'
spec = importlib.util.spec_from_file_location('workspace_batch_probe', SCRIPTS / 'batch_probe.py')
probe = importlib.util.module_from_spec(spec)
with patch.object(sys, 'path', [str(SCRIPTS), *sys.path]):
    spec.loader.exec_module(probe)


def snapshot():
    return {'screen': [1800, 1182], 'otherDisplays': [], 'windows': [
        {'id': 7, 'pid': 21, 'bundle': 'dev.zed.Zed', 'base': [0, 52, 892, 1130],
         'transform': [1, 0, 0, 1, 0, -52]},
        {'id': 8, 'pid': 22, 'bundle': 'com.openai.chat', 'base': [908, 52, 892, 1130],
         'transform': [1, 0, 0, 1, -908, -52]},
    ]}


class WorkspaceBatchProbeTests(unittest.TestCase):
    def test_capability_rejects_old_or_missing_flag_without_writes(self):
        for version, flags in ((b'2.1.45', 0x1d), (b'2.1.46', 0x1d), (b'2.1.45', 0x10000)):
            with patch.object(probe, 'request', return_value=version + b'\0' + struct.pack('<I', flags) + b'\n') as request:
                with self.assertRaisesRegex(RuntimeError, 'No windows moved'):
                    probe.require_batch()
                request.assert_called_once_with(1)
        with patch.object(probe, 'request', return_value=b'2.1.46\0' + struct.pack('<I', 0x10000) + b'\n'):
            probe.require_batch()

    def test_groups_unit_scale_translations_and_restores_both_origins(self):
        entries = probe.plan(snapshot(), [7, 8], -452)
        with patch.object(probe, 'request', return_value=b'\0') as request:
            self.assertTrue(probe.send_batch(entries))
            request.assert_called_once_with(0x16, struct.pack('<IIfffIfff', 2, 7, 0, -452, 1, 8, 908, -452, 1))
        translated = snapshot()
        for window in translated['windows']:
            window['transform'][-1] = 452
        observe = Mock(side_effect=[translated, snapshot()])
        with patch.object(probe, 'request', side_effect=TimeoutError()) as request, patch.object(probe.time, 'sleep'):
            probe.restore(observe, entries)
            request.assert_called_once_with(0x16, struct.pack('<IIfffIfff', 2, 7, 0, 52, 1, 8, 908, 52, 1))

    def test_does_not_restore_if_a_different_effect_owns_a_window(self):
        entries = probe.plan(snapshot(), [7, 8], -452)
        changed = snapshot()
        changed['windows'][1]['transform'][0] = .5
        with patch.object(probe, 'request') as request:
            with self.assertRaisesRegex(RuntimeError, 'Unrecognized transform'):
                probe.restore(lambda _: changed, entries)
            request.assert_not_called()

    def test_restores_drawing_to_the_new_base_if_window_was_parked(self):
        entries = probe.plan(snapshot(), [7], -452)
        parked = snapshot()
        parked['windows'][0]['base'][0] = 1799
        parked['windows'][0]['transform'][-1] = 452
        restored = snapshot()
        restored['windows'][0]['base'][0] = 1799
        restored['windows'][0]['transform'][-2] = -1799
        observe = Mock(side_effect=[parked, restored])
        with patch.object(probe, 'request', return_value=b'\0') as request, patch.object(probe.time, 'sleep'):
            probe.restore(observe, entries)
            request.assert_called_once_with(0x16, struct.pack('<IIfff', 1, 7, 1799, 52, 1))
        self.assertEqual(observe.call_args.args, ([7],))

    def test_rejects_cross_display_path(self):
        geometry = snapshot()
        geometry['otherDisplays'] = [[0, -820, 1024, 820]]
        with self.assertRaisesRegex(RuntimeError, 'second display'):
            probe.plan(geometry, [7, 8], -452)
