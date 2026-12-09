"""Vérifie le catalogue natif de production sans UIKit sur le runner macOS."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent


def source(path):
    return (root / path).read_text(encoding="utf-8")


def segment(text, start, end="@end"):
    first = text.index(start)
    return text[first:text.index(end, first)]


host = source("AccioPC/Donnees/AccioHost.m")
hint = segment(host, "- (BOOL)usesNativeTransport {", "- (NSUInteger)hash {")
catalogue = segment(source("AccioPC/Network/AccioCatalogue.m"), "@implementation AccioCatalogue")
routes = segment(source("AccioPC/Network/AccioRoutes.m"), "+ (void)bureauLearnNativeRouteForHost:")
probe = segment(source("AccioPC/Network/AccioSonde.m"), "- (void)discoverNativeRoute {")
transport = segment(source("AccioPC/Utility/BureauServices.m"), "NSData *BureauNativePin(",
                    "static NSTimeInterval BureauCanalNow(")
with tempfile.TemporaryDirectory(prefix="accio-catalogue-") as temporary:
    work = Path(temporary)
    (work / "catalogue-under-test.inc").write_text(
        "@implementation AccioHost\n" + hint + "@end\n" + transport + catalogue + "@end\n"
        "@implementation AccioRoutes\n" + routes + "@end\n"
        "@implementation AccioSonde\n" + probe + "@end\n",
        encoding="utf-8")
    executable = work / "test-catalogue"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                    "-framework", "Foundation", "-I", str(work),
                    str(root / "BuildScripts/Tests/catalogue.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
