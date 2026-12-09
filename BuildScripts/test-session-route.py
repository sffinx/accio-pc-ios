"""Exécute le lancement et le routage iOS réels sans moteur Moonlight lié."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
manager = (root / "AccioPC/Stream/AccioSession.m").read_text(encoding="utf-8")
connection = (root / "AccioPC/Stream/AccioConnexion.m").read_text(encoding="utf-8")
launch = manager[manager.index("- (void)main {"):manager.index("- (void)startConnection {")]
route = connection[connection.index("static PunktfunkConnection *nativeInput;"):
                   connection.index("int AccioSendMouseMoveEvent(")]
start = connection[connection.index("- (void)main {"):connection.index("- (BOOL)fenetreVideo:")]

with tempfile.TemporaryDirectory(prefix="accio-session-route-") as temporary:
    work = Path(temporary)
    (work / "route-under-test.inc").write_text(route, encoding="utf-8")
    (work / "launch-under-test.inc").write_text(launch, encoding="utf-8")
    (work / "connection-under-test.inc").write_text(start, encoding="utf-8")
    executable = work / "test-session-route"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                    "-framework", "Foundation", "-I", str(work),
                    str(root / "BuildScripts/Tests/session-route.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
