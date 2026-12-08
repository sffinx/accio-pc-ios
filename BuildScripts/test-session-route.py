"""Exécute le lancement et le routage iOS réels sans moteur Moonlight lié."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
manager = (root / "Limelight/Stream/StreamManager.m").read_text(encoding="utf-8")
connection = (root / "Limelight/Stream/Connection.m").read_text(encoding="utf-8")
launch = manager[manager.index("- (void)main {"):manager.index("- (void)startConnection {")]
route = connection[connection.index("static PunktfunkConnection *nativeInput;"):
                   connection.index("int AccioSendMouseMoveEvent(")]
stop = connection[connection.index("-(void) terminate"):connection.index("-(id) initWithConfig:")]
start = connection[connection.index("-(void) main"):connection.index("// This operation owns the transport")]
# The following #if belongs to runNativeConnection, outside the tested method.
start = start[:start.rindex("#if !TARGET_OS_TV")]

with tempfile.TemporaryDirectory(prefix="accio-session-route-") as temporary:
    work = Path(temporary)
    (work / "route-under-test.inc").write_text(route, encoding="utf-8")
    (work / "launch-under-test.inc").write_text(launch, encoding="utf-8")
    (work / "connection-under-test.inc").write_text(stop + start, encoding="utf-8")
    executable = work / "test-session-route"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                    "-framework", "Foundation", "-I", str(work),
                    str(root / "BuildScripts/Tests/session-route.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
