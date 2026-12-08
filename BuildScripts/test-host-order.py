"""Vérifie le choix du PC principal de production sans modifier son interface."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
source = (root / "Limelight/ViewControllers/MainFrameViewController.m").read_text(encoding="utf-8")
start = source.index("- (NSString *)bureauChooseHero:")
end = source.index("\n// The lead never changes", start)
with tempfile.TemporaryDirectory(prefix="accio-host-order-") as temporary:
    work = Path(temporary)
    (work / "host-order-under-test.inc").write_text(
        "@implementation MainFrameViewController\n" + source[start:end] + "\n@end\n",
        encoding="utf-8")
    executable = work / "test-host-order"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                    "-framework", "Foundation", "-I", str(work),
                    str(root / "BuildScripts/Tests/host-order.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
