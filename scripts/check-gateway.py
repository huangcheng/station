"""Stop only the disposable listening gateway. Its clients must reconnect."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys
import time
from urllib.request import urlopen

work = Path(sys.argv[1]).resolve()
gateway = work / "rel-b"
guard = 'os:getenv("ICE_CONFIG") =:= ' + json.dumps(str(work / "node-b.xml")) + "."
if subprocess.check_output(["./bin/station", "eval", guard], cwd=gateway, timeout=10).strip() != b"true":
    raise RuntimeError("Wrong gateway configuration")
with urlopen("http://127.0.0.1:18001/playout", timeout=10) as local, \
        urlopen("http://127.0.0.1:18002/playout", timeout=10) as remote:
    assert remote.read(16384)
    with ThreadPoolExecutor(1) as controller:
        stopping = controller.submit(subprocess.run, ["./bin/station", "stop"],
                                     cwd=gateway, check=True, timeout=20)
        deadline = time.monotonic() + 20
        while remote.read(2048):
            assert time.monotonic() < deadline, "Gateway socket failed to close"
        stopping.result()
    capture = work / "origin-during-restart.mp3"
    data = local.read(160000)
    assert len(data) == 160000, "Direct origin listener ended with the gateway"
    capture.write_bytes(data[-48000:])
    subprocess.run([sys.executable, Path(__file__).with_name("check-tone.py"), capture, "440"], check=True)
print("Gateway stopped, listener closed, direct origin listener still decoding")
