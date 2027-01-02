"""Local rehearsal. No SSH, systemd changes or real library."""
import hashlib
import importlib.util
import os
import shlex
import sys
import time
import json
from unittest.mock import patch
from pathlib import Path
import tempfile
import subprocess
import unittest
import wave


def script(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    implementation = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(implementation)
    return implementation


rollout = script("fleet-rollout")
installer = script("install-agent")
library = script("publish-library")
agent = script("station-edge")
certificates = script("rotate-certificate")
OLD, NEW = "sha256:"+"a"*64, "sha256:"+"b"*64
TARGET = dict(host="studio", directory="/srv/radio", service="edge", compose="compose.yaml",
              image="station@" + NEW, maintenance_confirmed=True)


class FleetTools(unittest.TestCase):
    def test_rollout_health_and_rollback(self):
        for fail in (False, True):
            commands = []
            current = OLD

            def run(node, command):
                nonlocal current
                self.assertEqual(node, TARGET)
                commands.append(command)
                if "ps -q" in command:
                    return "abcd"*16
                if command.startswith("docker inspect"):
                    return current + (" unhealthy" if fail and current == NEW else " healthy")
                if command.startswith("docker image inspect"):
                    return NEW
                if command.startswith("umask"):
                    self.assertIn("--no-deps --no-build --pull never edge", command)
                    current = OLD if "station-rollback/edge" in command else NEW
                return ""

            rollout.deploy(TARGET, False, run)
            self.assertFalse(any(" up " in cmd for cmd in commands))
            if fail:
                with self.assertRaises(RuntimeError):
                    rollout.deploy(TARGET, True, run)
                self.assertEqual(current, OLD)
                self.assertTrue(any("image tag "+OLD in s for s in commands))
                self.assertEqual(len([c for c in commands if " up " in c]), 2)
            else:
                rollout.deploy(TARGET, True, run)
                self.assertEqual(current, NEW)
            self.assertEqual(commands[-1], "mv station-edge.image.json.next station-edge.image.json")

    def test_inventory_and_service(self):
        with self.assertRaises(ValueError):
            rollout.validate(dict(TARGET, image="station:latest"))
        with self.assertRaises(ValueError):
            installer.unit("http://radio.example.com", 9101)
        data = installer.unit("https://radio.example.com", 9101)
        self.assertIn("LoadCredential=membership:", data)
        self.assertIn("RuntimeDirectoryMode=0700", data)
        self.assertIn("ExecStartPre=/usr/bin/install -m 0600 %d/membership %t/station-agent-private/membership", data)
        self.assertIn("--port 9101 --state %t/station-agent-private/membership", data)
        self.assertIn("StateDirectoryMode=0700", data)
        self.assertIn("/agent-runner.py", data)
        self.assertNotIn("PASSWORD", data)

    def test_new_install_credential_modes_and_staging(self):
        runner = script("agent-runner")
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            base, root = folder / "etc", folder / "lib"
            base.mkdir(mode=0o700)
            admin = base / "admin"
            admin.write_text("test-password")
            admin.chmod(0o600)
            system = folder / "station-agent.service"
            mapping = {"/etc/station-agent": base, "/usr/local/lib/station-agent": root,
                       "/etc/systemd/system/station-agent.service": system, "/run/systemd/system": folder}
            argv = ["install-agent.py", "https://radio.example.com", "--apply", "--connect", "--manage",
                    "--allow-root", "/media/test"]
            original = Path.stat
            def stat(path, *args, **kwargs):
                info = original(path, *args, **kwargs)
                return type(info)((*info[:4], 0, *info[5:]))

            def invoke(command):
                with patch.object(installer, "Path", lambda p: mapping.get(str(p), Path(p))), \
                        patch.object(installer.os, "geteuid", return_value=0), \
                        patch.object(installer.os, "umask"), patch.object(Path, "stat", stat), \
                        patch.object(sys, "argv", command), patch.object(installer.subprocess, "run") as calls:
                    installer.main()
                    return [call.args[0] for call in calls.call_args_list]

            calls = invoke(argv)
            self.assertEqual(calls[0][-3:], ["--state", base / "membership", "--claim-only"])
            self.assertEqual(calls[-1], ["systemctl", "enable", "--now", "station-agent.service"])
            self.assertTrue((root / "agent-runner.py").is_file())
            self.assertEqual((root / "agent.py").read_bytes(), Path(agent.__file__).read_bytes())
            self.assertEqual(system.stat().st_mode & 0o777, 0o644)
            runtime = folder / "run" / "station-agent-private"
            runtime.mkdir(parents=True, mode=0o700)
            pre = next(line.split("=", 1)[1] for line in system.read_text().splitlines()
                       if line.startswith("ExecStartPre="))
            credential = base / "membership"
            for mode in (0o400, 0o440):
                credential.write_bytes(os.urandom(32))
                credential.chmod(mode)
                subprocess.run(shlex.split(pre.replace("%d", str(base)).replace("%t", str(runtime.parent))),
                               check=True)
                private = runtime / "membership"
                self.assertEqual(private.stat().st_mode & 0o777, 0o600)
                self.assertEqual(private.read_bytes(), credential.read_bytes())
                self.assertEqual(credential.stat().st_mode & 0o777, mode)
                credential.chmod(0o600)
            with self.assertRaises(SystemExit):
                invoke(argv)
            # Upgrade an existing installer unit in place, retaining its credential.
            before = credential.read_bytes()
            (root / "agent-runner.py").unlink()
            system.write_text(system.read_text().replace("agent-runner.py", "agent.py")
                              .replace("%t/station-agent-private", "%d"))
            legacy = system.read_bytes()
            adopt = [arg for arg in argv if arg != "--connect"] + ["--adopt"]
            with self.assertRaises(SystemExit):
                invoke(adopt[:-2] + ["/different", "--adopt"])
            self.assertEqual(invoke(adopt), [["systemctl", "daemon-reload"],
                                              ["systemctl", "restart", "station-agent.service"]])
            self.assertEqual(credential.read_bytes(), before)
            self.assertEqual((base / "legacy.service").read_bytes(), legacy)
            candidate = folder / "candidate.py"
            candidate.write_bytes(b"# staged build\n")
            target = installer.stage(root, candidate)
            self.assertEqual(target, hashlib.sha256(candidate.read_bytes()).hexdigest())
            self.assertEqual((root / "staged").read_text(), target)
            path = runner.resolve(root, target)
            self.assertEqual(path.read_bytes(), candidate.read_bytes())
            path.write_text("# modified")
            with self.assertRaises(ValueError):
                runner.resolve(root, target)
            with self.assertRaises(ValueError):
                runner.resolve(root, "../file")
            self.assertEqual(credential.read_bytes(), before)

    def test_supervisor_restart_during_trial_keeps_committed_build(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            runner = root / "agent-runner.py"
            runner.write_bytes(Path(__file__).with_name("agent-runner.py").read_bytes())
            candidate = root / "trial.py"
            candidate.write_text("from pathlib import Path\nimport time\n"
                                 "Path('started').touch()\ntime.sleep(30)\n")
            target = installer.stage(root, candidate)
            current = root / "agent.py"
            current.write_text(
                "from pathlib import Path\nimport os, json\n"
                "job = Path('job')\n"
                "if job.exists():\n"
                "    message = job.read_bytes()\n"
                "    job.unlink()\n"
                "    os.write(int(os.environ['STATION_RUNNER_FD']), message)\n"
                "else:\n"
                "    Path('resumed').touch()\n")
            build = hashlib.sha256(current.read_bytes()).hexdigest()
            (root / "job").write_text(json.dumps(dict(current=build, id="1"*32, target=target)))
            selected = root / "selection.json"
            selected.write_text(json.dumps(dict(current=build)))
            env = dict(os.environ, STATE_DIRECTORY=str(root))
            proc = subprocess.Popen([sys.executable, runner], cwd=root, env=env)
            try:
                for _ in range(100):
                    if (root / "started").exists():
                        break
                    time.sleep(.05)
                self.assertTrue((root / "started").exists())
            finally:
                proc.terminate()
                proc.wait(timeout=4)
            self.assertEqual(json.loads(selected.read_text()), {"current": build})
            subprocess.run([sys.executable, runner], cwd=root, env=env, check=True, timeout=5)
            self.assertTrue((root / "resumed").exists())

    def test_device_installer(self):
        self.assertIn("--manage --allow-root /media/test",
                      installer.unit("https://radio.example.com", 9101, True, ["/media/test"]))
        for path in ("/a/../b", "relative", "/a --claim", "/%d"):
            with self.assertRaises(ValueError):
                installer.unit("https://radio.example.com", 9101, True, [path])
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp)
            tls = base / "tls"
            tls.mkdir()
            for name in ("ca.pem", "node.key", "node.pem"):
                (tls / name).touch()
            (base / "audio").mkdir()
            value = dict(node="studio@studio", gateway="radio@radio", role="hybrid", cookie="a"*32, port=24861,
                         image=TARGET["image"], media=[str(base / "audio")], address="192.0.2.1")
            profile = base / "transport.json"
            profile.write_text(json.dumps(value))
            profile.chmod(0o600)
            original = Path.stat
            def stat(path, *args, **kwargs):
                info = original(path, *args, **kwargs)
                if path != profile:
                    return info
                return type(info)((*info[:4], 0, *info[5:]))
            with patch.object(Path, "stat", stat), patch.object(installer.os, "chown"), \
                    patch.object(installer.subprocess, "run") as docker, \
                    patch.object(installer.http.client, "HTTPConnection") as client:
                response = client.return_value.getresponse.return_value
                response.status = 200
                response.read.return_value = json.dumps(dict(node=value["node"], edge=dict(role="hybrid", mode="isolated")))
                self.assertEqual(installer.bootstrap(base, 9101), ["/media/library-1"])
                command = docker.call_args.args[0]
                self.assertEqual(command[-1], value["image"])
                self.assertIn("127.0.0.1:9101:9101", command)
                self.assertTrue(any("dst=/media/library-1,readonly" in arg for arg in command))
                self.assertNotIn(value["cookie"], " ".join(command))
                self.assertIn("STATION_MANAGED_ROLE=hybrid", (base / "node/container.env").read_text())
                with self.assertRaises(SystemExit):
                    installer.bootstrap(base, 9101)

    def test_remote_management_is_scoped(self):
        calls = []
        def call(method, path, body=None):
            calls.append((method, path, body))
            if path == "/library/roots":
                return 200, {"roots": []}
            if path == "/playlists/preview":
                return 200, {"tracks": 0}
            raise AssertionError(path)
        roots = {"method": "PUT", "path": "/library/roots", "body": {
            "roots": ["/private"], "revision": agent.version({"roots": []})}}
        self.assertEqual(agent.manage(roots, call, {"/media"})[0], 409)
        draft = dict(name="test", order="shuffle", entries=[dict(type="genre", value="Jazz")])
        self.assertEqual(agent.manage(dict(method="POST", path="/playlists", body=draft), call, set())[0], 409)
        self.assertEqual(calls[-1][1], "/playlists/preview")
        with self.assertRaises(ValueError):
            agent.manage(dict(method="PUT", path="/network/lease"), call, set())
        self.assertEqual(len(calls), 2)

    def test_metrics(self):
        info = {"peers": [{"node": "peer", "connected": False}], "mounts": [{"mount": "/live"}]}
        before = (1, 100, 30, 400, 200)
        now = (3, 200, 80, 600, 300)
        sample = agent.measurements(info, before, now, 10, None)
        self.assertEqual((sample["cpu"], sample["tx_bps"], sample["rx_bps"]), (50, 400, 800))
        self.assertEqual(sample["peers"], [])
        self.assertEqual(sample["mounts"], ["/live"])
        self.assertNotIn("hosted", sample)
        info.update(node="local", mounts=[dict(mount="/live", owner="peer")])
        self.assertEqual(agent.measurements(info, None, None, None, None)["hosted"], 0)
        info["mounts"].append(dict(mount="/local", owner="local"))
        self.assertEqual(agent.measurements(info, None, None, None, None)["hosted"], 1)
        self.assertNotIn("cpu", agent.measurements(info, None, None, None, None))

    def test_standby_writes_only_previewed_selection(self):
        calls = []
        draft = dict(source="main", order="sorted", entries=[dict(type="album", value="Program")])

        def call(method, path, data=None):
            calls.append((method, path, data))
            return dict(order="sorted", entries=[], tracks=count)
        count = 0
        self.assertEqual(agent.mirror("reserve", draft, call), "Empty selection")
        self.assertEqual([c[0] for c in calls], ["GET", "POST"])
        count = 3
        self.assertEqual(agent.mirror("reserve", draft, call), "Updated")
        self.assertEqual(calls[-1], ("PUT", "/playlists/reserve", dict(order="sorted", entries=draft["entries"])))
        with self.assertRaises(ValueError):
            agent.mirror("main", draft, call)

    def test_certificate_rotation(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            old, new = root / "v1", root / "v2"
            old.mkdir()
            new.mkdir()
            (root/"current").symlink_to("v1")
            def generate(*args):
                subprocess.run(["openssl", *args], cwd=new, check=True, capture_output=True)
            generate("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=TestCA",
                     "-out", "ca.pem", "-keyout", "ca.key")
            generate("req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost",
                     "-out", "request.csr", "-keyout", "node.key")
            (new/"ext").write_text("subjectAltName=DNS:localhost\nextendedKeyUsage=clientAuth,serverAuth\n")
            generate("x509", "-req", "-extfile", "ext", "-in", "request.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
                     "-days", "1", "-CAcreateserial", "-out", "node.pem")
            (new/"node.key").chmod(0o600)
            (old/"ca.pem").write_bytes((new/"ca.pem").read_bytes())
            with self.assertRaises(subprocess.CalledProcessError):
                certificates.select(root, "v2", "wrong.example.com", True)
            certificates.select(root, "v2", "localhost")
            self.assertEqual((root/"current").resolve(), old.resolve())
            certificates.select(root, "v2", "localhost", True)
            self.assertEqual((root/"current").resolve(), new.resolve())

    def test_publish(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp)/"source"
            source.mkdir()
            target = Path(temp)/"copy"
            recording = source/"test.wav"
            with wave.open(str(recording), "wb") as f:
                f.setparams((1, 2, 8000, 0, "NONE", ""))
                f.writeframes(bytes(16000))
            (source/"notes.txt").write_text("ignore")
            library.publish(source, target)
            self.assertFalse(target.exists())
            library.publish(source, target, True)
            self.assertFalse((target/"notes.txt").exists())
            self.assertEqual(recording.read_bytes(), (target/"test.wav").read_bytes())
            with self.assertRaises(ValueError):
                library.publish(source, target, True)


if __name__ == "__main__":
    unittest.main()
