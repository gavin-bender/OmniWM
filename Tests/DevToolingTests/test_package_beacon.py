import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
REMOTE = "https://github.com/gavin-bender/vorssaint-utils.git"


@unittest.skipUnless(sys.platform == "darwin", "Beacon packaging requires macOS plist tools")
class BeaconPackagingTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="omni beacon ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        scripts = self.root / "Scripts"
        scripts.mkdir()
        for name in ("package-beacon.sh", "build-beacon.py"):
            shutil.copy2(ROOT / "Scripts" / name, scripts / name)
        self.host = self.root / "OmniWM Dev.app"
        self.plist = self.host / "Contents/Info.plist"
        self.helper = self.host / "Contents/Helpers/Beacon.app"
        self.cache = self.root / ".build/beacon"
        self.marker = self.cache / "last-successful"
        self.source = self.root / "fake origin"
        self.source.mkdir()
        self.git("init", "-q", "-b", "codex/beacon-launcher")
        self.builds = self.root / "builds"
        tools = self.root / "tools"
        tools.mkdir()
        # Exercise real shallow Git fetches against a local repository. Only
        # the Swift compiler and code signing are simulated.
        self.env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}",
                        GIT_CONFIG_COUNT="1", GIT_ALLOW_PROTOCOL="file",
                        GIT_CONFIG_KEY_0=f"url.{self.source.as_uri()}.insteadOf",
                        GIT_CONFIG_VALUE_0=REMOTE, BUILD_LOG=str(self.builds))
        self.env.pop("OMNIWM_BEACON_SOURCE", None)
        signer = tools / "codesign"
        signer.write_text("""#!/bin/bash
set -eu
target="${!#}"
test -e "$target"
if [[ "$1" == --verify ]]; then
    test -f "$target/Contents/MacOS/Beacon"
    ! grep -q invalid "$target/Contents/MacOS/Beacon"
elif [[ "${FAIL_SIGN:-}" == yes ]]; then
    exit 1
fi
""")
        signer.chmod(0o755)
        launcher = self.source / "Sources/Vorssaint/Services/CommandBar/BeaconWorkspaceLaunch.swift"
        launcher.parent.mkdir(parents=True)
        launcher.touch()
        descriptions = {f"NS{location}UsageDescription": location for location in
                        ("DesktopFolder", "DocumentsFolder", "NetworkVolumes", "RemovableVolumes")}
        (self.source / "Info.plist").write_bytes(plistlib.dumps(descriptions))
        (self.source / "build.sh").write_text("""set -eu
test "$1" = --beacon
cat version >> "$BUILD_LOG"
if grep -q broken version; then exit 1; fi
app=build/stage.noindex/Beacon.app/Contents
mkdir -p "$app/MacOS" "$app/Frameworks"
cp version "$app/MacOS/Beacon"
touch "$app/Frameworks/libVorssaintNowPlaying.dylib"
cp Info.plist "$app/"
""")
        self.first = self.commit("one")

    def git(self, *args):
        return subprocess.check_output(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com",
                                        "-c", "commit.gpgsign=false", *args], cwd=self.source, text=True).strip()

    def commit(self, version):
        (self.source / "version").write_text(version + "\n")
        self.git("add", ".")
        self.git("commit", "-qm", version)
        return self.git("rev-parse", "HEAD")

    def package(self, *, success=True, **environment):
        if self.host.exists():
            shutil.rmtree(self.host)
        self.plist.parent.mkdir(parents=True)
        self.plist.write_bytes(plistlib.dumps({}))
        result = subprocess.run(["bash", self.root / "Scripts/package-beacon.sh", self.host, "-"],
                                env={**self.env, **environment}, text=True, capture_output=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def assert_revision(self, revision, version):
        self.assertEqual(plistlib.loads(self.plist.read_bytes())["OMNIWMBeaconGitHash"], revision)
        self.assertEqual(self.marker.read_text().strip(), revision)
        self.assertEqual((self.helper / "Contents/MacOS/Beacon").read_text().strip(), version)

    def test_first_build_cache_hit_and_branch_update(self):
        self.assertIn(self.first, self.package())
        self.assert_revision(self.first, "one")
        trace = self.root / "git.trace"
        self.assertIn("unchanged", self.package(GIT_TRACE=str(trace)))
        self.assertIn("git ls-remote", trace.read_text())
        self.assertNotIn("git fetch", trace.read_text())
        self.assert_revision(self.first, "one")
        second = self.commit("two")
        self.assertIn(second, self.package())
        self.assert_revision(second, "two")
        self.assertEqual(self.builds.read_text().splitlines(), ["one", "two"])

    def test_offline_without_usable_cache(self):
        self.source.rename(self.root / "unreachable")
        self.assertIn("OMNIWM_BEACON_SOURCE=off", self.package(success=False))
        self.assertFalse(self.helper.exists())

    def test_damaged_cache_rebuilds_when_online(self):
        self.package()
        binary = self.cache / self.first / "build/stage.noindex/Beacon.app/Contents/MacOS/Beacon"
        binary.write_text("invalid")
        self.package()
        self.assert_revision(self.first, "one")
        self.assertEqual(self.builds.read_text().splitlines(), ["one", "one"])

    def test_bad_update_preserves_verified_offline_bundle(self):
        self.package()
        for version in ("broken", "invalid", "unsigned"):
            self.commit(version)
            self.package(success=False, FAIL_SIGN="yes" if version == "unsigned" else "no")
            self.assertEqual(self.marker.read_text().strip(), self.first)
        self.source.rename(self.root / "unreachable")
        self.assertIn("offline fallback", self.package())
        self.assert_revision(self.first, "one")
        (self.cache / self.first / "build/stage.noindex/Beacon.app/Contents/MacOS/Beacon").unlink()
        self.assertIn("no verified build", self.package(success=False))

    def test_local_and_disabled_overrides_bypass_cache(self):
        self.package(OMNIWM_BEACON_SOURCE="off")
        self.assertFalse(self.helper.exists())
        self.package(success=False, OMNIWM_BEACON_SOURCE=str(self.root / "missing"))
        self.package(OMNIWM_BEACON_SOURCE=str(self.source))
        self.assertTrue(self.helper.exists())
        self.assertFalse(self.cache.exists())
