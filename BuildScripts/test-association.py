"""Vérifie les formats réels du QR et du code manuel sur macOS."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
source = (root / "AccioPC/Ecrans/AccioAccueil.m").read_text(encoding="utf-8")
parser = source[source.index('static NSString *const BureauBase32Alphabet'):source.index('#pragma mark Scanner')]
parser += source[source.index('static NSString *BureauFormatManualCode('):source.index('// « Saisir le code »:')]
header = (root / "AccioPC/Utility/BureauAssociation.h").read_text(encoding="utf-8")
header = header[header.index('@interface BureauAssociation'):header.index('// Full-screen camera')]
with tempfile.TemporaryDirectory(prefix="accio-association-") as temporary:
    work = Path(temporary)
    (work / "association-under-test.inc").write_text(header + parser, encoding="utf-8")
    executable = work / "test-association"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                    "-framework", "Foundation", "-I", str(work), "-I", str(root / "AccioPC/Utility"),
                    str(root / "BuildScripts/Tests/association.m"), str(root / "AccioPC/Utility/AccioOutils.m"),
                    "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
