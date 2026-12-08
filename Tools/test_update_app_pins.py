import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOL = Path(__file__).with_name("update-app-pins.py")
OLD = "1" * 40
NEW = "2" * 40


def project(root, name, repo):
    target = root / (name + ".xcodeproj")
    target.mkdir()
    refs = []
    for url in [repo, "example/other"]:
        refs.append(f'isa = XCRemoteSwiftPackageReference; repositoryURL = "https://github.com/{url}"; '
                    f'requirement = {{ kind = revision; revision = {OLD}; }};')
    (target / "project.pbxproj").write_text("\n".join(refs))
    return target


class UpdatePinsTests(unittest.TestCase):
    def test_preflight_multiple_projects_and_check_for_drift(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            a = project(root, "A", "scalemule/ios")
            b = project(root, "B", "scalemule/ios.git")
            wrong = project(root, "C", "example/ios")
            command = [sys.executable, str(TOOL), "--revision", NEW]
            def run(*args):
                return subprocess.run(command + list(args), capture_output=True).returncode
            self.assertEqual(run("--check", a, b), 1)
            self.assertEqual(run(a, wrong), 2)
            self.assertNotIn(NEW, (a / "project.pbxproj").read_text())
            self.assertEqual(run(a, b), 0)
            self.assertEqual(run("--check", a, b), 0)
            for app in [a, b]:
                text = (app / "project.pbxproj").read_text()
                self.assertEqual(text.count(NEW), 1)
                self.assertEqual(text.count(OLD), 1)


if __name__ == "__main__":
    unittest.main()
