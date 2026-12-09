"""Ouvre une base créée par le modèle de la version 160 avec la couche de données actuelle."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
# Modèle Core Data de la version 160. Il n'est plus dans l'appli : il sert seulement de référence.
VERSION_160 = "524ebb185fe16d2f2ef4a97d533c96423c718f2c"
MODELE = "AccioPC/AccioPC.xcdatamodeld/AccioPC v1.10.xcdatamodel/contents"
SOURCES = ["Donnees/AccioSchema.m", "Donnees/AccioStore.m", "Donnees/AccioHost.m", "Donnees/AccioApp.m",
           "Utility/AccioOutils.m", "Utility/Journal.m"]

with tempfile.TemporaryDirectory(prefix="accio-donnees-") as temporary:
    work = Path(temporary)
    modele = work / "Version160.xcdatamodel"
    modele.mkdir()
    (modele / "contents").write_bytes(
        subprocess.check_output(["git", "-C", str(root), "show", f"{VERSION_160}:{MODELE}"]))
    subprocess.run(["xcrun", "momc", str(modele), str(work / "Version160.mom")], check=True)
    executable = work / "test-donnees"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                    "-I", str(root / "AccioPC/Donnees"), "-I", str(root / "AccioPC/Utility"),
                    "-framework", "Foundation", "-framework", "CoreData",
                    str(root / "BuildScripts/Tests/donnees.m"), *[str(root / "AccioPC" / s) for s in SOURCES],
                    "-o", str(executable)], check=True)
    subprocess.run([str(executable), str(work / "Version160.mom"), str(work)], check=True, timeout=60)
