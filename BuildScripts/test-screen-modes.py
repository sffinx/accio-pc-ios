"""Exécute le stockage et la sélection réels des modes, sans modifier leur interface."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
source = (root / "Limelight/ViewControllers/MainFrameViewController.m").read_text(encoding="utf-8")
declarations = source[source.index("typedef NS_ENUM(NSInteger, BureauScreenMode)"):source.index("#if DEBUG", source.index("typedef NS_ENUM(NSInteger, BureauScreenMode)"))]
# Le réglage de recadrage voisin ne fait pas partie de cette sélection.
declarations = "\n".join(line for line in declarations.splitlines() if "BUREAU_SCREEN_FILL_KEY" not in line)
functions = []
for signature in ["static NSString *BureauScreenModeId(", "static NSDictionary *BureauScreenAbilities(",
                  "static NSString *BureauScreenUnavailable(", "static BureauScreenMode BureauScreenStoredChoice(",
                  "static BureauScreenMode BureauScreenChoice(", "static void BureauScreenSetChoice(",
                  "static BOOL BureauScreenRememberModes(", "static NSNumber *BureauScreenNextVersion("]:
    start = source.index(signature)
    functions.append(source[start:source.index("\n}", start) + 2])
with tempfile.TemporaryDirectory(prefix="accio-screen-modes-") as temporary:
    work = Path(temporary)
    (work / "modes-under-test.inc").write_text(declarations + "\n" + "\n".join(functions), encoding="utf-8")
    executable = work / "test-screen-modes"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror", "-framework", "Foundation",
                    "-I", str(work), str(root / "BuildScripts/Tests/screen-modes.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
