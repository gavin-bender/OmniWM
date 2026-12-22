import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class DevInstallTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="omniwm-dev-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / "OmniWM"
        scripts = self.root / "Scripts"
        scripts.mkdir(parents=True)
        source = Path(__file__).resolve().parents[2] / "Scripts" / "omniwm-dev.sh"
        self.script = scripts / source.name
        shutil.copy2(source, self.script)
        self.write_command(
            scripts / "package-app.sh",
            'mkdir -p "$OMNIWM_TEST_ROOT/dist/$OMNIWM_APP_NAME.app"\n'
            'printf built > "$OMNIWM_TEST_ROOT/dist/$OMNIWM_APP_NAME.app/new-build"\n',
        )
        tools = self.root / "tools"
        tools.mkdir()
        self.write_command(tools / "osascript", "printf '0\\n'\n")
        self.write_command(tools / "pgrep", "exit 1\n")
        self.write_command(tools / "sleep", "exit 0\n")
        self.write_command(tools / "open", 'touch "$OMNIWM_TEST_ROOT/opened"\n')
        self.config = self.root / "config"
        self.release_config = self.config / "omniwm"
        self.release_config.mkdir(parents=True)
        self.dev_config = self.config / "omniwm-dev"
        self.dev_app = self.root / "Applications" / "OmniWM Dev.app"
        self.environment = {
            **os.environ,
            "PATH": f"{tools}:{os.environ['PATH']}",
            "OMNIWM_TEST_ROOT": str(self.root),
            "OMNIWM_DEV_INSTALL_DIR": str(self.dev_app.parent),
            "OMNIWM_RELEASE_APP": str(self.root / "Release.app"),
            "XDG_CONFIG_HOME": str(self.config),
        }
        self.environment.pop("OMNIWM_DEV_APP_NAME", None)
        self.environment.pop("OMNIWM_BEACON_SOURCE", None)

    @staticmethod
    def write_command(path, body):
        path.write_text("#!/bin/bash\nset -eu\n" + body)
        path.chmod(0o755)

    def install(self, action="install"):
        return subprocess.run(
            ["/bin/bash", str(self.script), action],
            env=self.environment,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_packaging_failure_keeps_the_running_installation(self):
        self.dev_app.mkdir(parents=True)
        previous_build = self.dev_app / "previous-build"
        previous_build.write_text("installed")
        self.write_command(self.root / "Scripts/package-app.sh", "exit 1\n")
        self.write_command(self.root / "tools/osascript", 'touch "$OMNIWM_TEST_ROOT/quit-requested"\n')

        result = self.install()

        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / "quit-requested").exists())
        self.assertEqual(previous_build.read_text(), "installed")
        self.assertFalse((self.root / "opened").exists())

    def set_remote_build(self, *, build="", sign=""):
        self.write_command(self.root / "Scripts/omniwm-remote-dev.sh", build or (
            'test "$2" = "OmniWM Dev"\n'
            'test "$3" = 0123456789ABCDEF0123456789ABCDEF01234567\n'
            'mkdir -p "$1/$2.app"\n'
            'touch "$1/$2.app/new-build"\n'
        ))
        self.write_command(self.root / "Scripts/sign-dev-app.sh", (
            'if [[ "$1" == identity ]]; then echo 0123456789ABCDEF0123456789ABCDEF01234567; exit 0; fi\n'
            'test "$4" = staged\n'
            'test -f "$1/new-build"\n'
        ) + sign)

    def test_remote_build_signs_and_installs_without_building_locally(self):
        self.set_remote_build(sign='touch "$1/signed"\n')
        self.write_command(self.root / "Scripts/package-app.sh", "exit 99\n")
        self.write_command(self.root / "tools/osascript", 'printf "0\\n"\n')

        result = self.install("install-remote")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.dev_app / "new-build").is_file())
        self.assertTrue((self.dev_app / "signed").is_file())
        self.assertTrue((self.root / "opened").is_file())

    def test_dev_builds_prefer_sibling_beacon_unless_overridden(self):
        observed = self.root / "beacon-source"
        record = 'printf "%s" "${OMNIWM_BEACON_SOURCE-unset}" > "$OMNIWM_TEST_ROOT/beacon-source"\nexit 1\n'
        self.write_command(self.root / "Scripts/package-app.sh", record)
        self.set_remote_build(build=record)
        sibling = self.root.parent / "vorssaint-utils"
        marker = sibling / "Sources/Vorssaint/Services/CommandBar/BeaconWorkspaceLaunch.swift"
        marker.parent.mkdir(parents=True)
        (sibling / "build.sh").touch()

        for action in ("install", "install-remote"):
            with self.subTest(action=action):
                marker.unlink(missing_ok=True)
                self.environment.pop("OMNIWM_BEACON_SOURCE", None)
                self.install(action)
                self.assertEqual(observed.read_text(), "unset")
                marker.touch()
                self.install(action)
                self.assertEqual(Path(observed.read_text()).resolve(), sibling.resolve())
                for override in ("upstream", "off", "../other-checkout"):
                    self.environment["OMNIWM_BEACON_SOURCE"] = override
                    self.install(action)
                    self.assertEqual(observed.read_text(), override)

    def test_remote_build_or_signing_failure_never_quits_the_app(self):
        self.dev_app.mkdir(parents=True)
        previous = self.dev_app / "previous-build"
        previous.write_text("installed")
        self.write_command(self.root / "tools/osascript", 'touch "$OMNIWM_TEST_ROOT/quit-requested"\n')
        for build, sign in (("exit 1\n", ""), ("", "exit 1\n")):
            with self.subTest(build=build, sign=sign):
                self.set_remote_build(build=build, sign=sign)
                self.assertNotEqual(self.install("install-remote").returncode, 0)
                self.assertFalse((self.root / "quit-requested").exists())
                self.assertEqual(previous.read_text(), "installed")

    def test_shutdown_timeout_preserves_installation_and_settings(self):
        self.dev_app.mkdir(parents=True)
        previous_build = self.dev_app / "previous-build"
        previous_build.write_text("installed")
        self.write_command(self.root / "tools" / "pgrep", "printf '123\\n'\n")

        result = self.install()

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("still running", result.stderr)
        self.assertEqual(previous_build.read_text(), "installed")
        self.assertFalse(self.dev_config.exists())
        self.assertFalse((self.root / "opened").exists())

    def test_settings_are_copied_once_as_an_independent_file(self):
        original = self.root / "original-settings.luau"
        original.write_text("return { gaps = { size = 8 } }\n")
        (self.release_config / "settings.luau").symlink_to(original)

        result = self.install()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.dev_app / "new-build").read_text(), "built")
        self.assertFalse((self.root / "dist" / self.dev_app.name).exists())
        dev_settings = self.dev_config / "settings.luau"
        self.assertFalse(dev_settings.is_symlink())
        self.assertEqual(dev_settings.read_text(), original.read_text())
        dev_settings.write_text("return { gaps = { size = 4 } }\n")
        previous_build = self.dev_app / "previous-build"
        previous_build.write_text("obsolete")
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.dev_app / "new-build").read_text(), "built")
        self.assertFalse((self.root / "dist" / self.dev_app.name).exists())
        self.assertFalse(previous_build.exists())
        self.assertEqual(dev_settings.read_text(), "return { gaps = { size = 4 } }\n")
        self.assertEqual(original.read_text(), "return { gaps = { size = 8 } }\n")

    def test_move_failure_stops_before_success_message_and_launch(self):
        self.write_command(self.root / "tools" / "mv", "exit 1\n")

        result = self.install()

        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("omniwm-dev: installed", result.stdout)
        self.assertFalse((self.root / "opened").exists())
        self.assertEqual(
            (self.root / "dist" / self.dev_app.name / "new-build").read_text(), "built"
        )

    def test_only_old_release_settings_leaves_dev_to_use_defaults(self):
        (self.release_config / "settings.toml").write_text("[gaps]\nsize = 21\n")
        result = self.install()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.dev_config.is_dir())
        self.assertFalse((self.dev_config / "settings.luau").exists())
        self.assertTrue((self.root / "opened").exists())
