"""Teste la géométrie de production avec CoreMedia et les coordonnées réelles."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
view = (root / "AccioPC/Input/AccioVueFlux.m").read_text(encoding="utf-8")
session = (root / "AccioPC/Ecrans/AccioEcranSession.m").read_text(encoding="utf-8")
renderer = (root / "AccioPC/Stream/AccioRenduVideo.m").read_text(encoding="utf-8")


def method(source, signature):
    start = source.index(signature)
    return source[start:source.index("\n}", start) + 2] + "\n"


assert "[self bureauApplyNativeVideoGeometry];" in renderer
with tempfile.TemporaryDirectory(prefix="accio-video-geometry-") as temporary:
    work = Path(temporary)
    (work / "view-under-test.inc").write_text("".join(method(view, signature) for signature in [
        "- (void)bureauSetVideoSize:", "- (void)layoutSubviews", "- (CGSize)tailleImage", "- (CGRect)cadreImage",
        "- (CGPoint)pointDansImage:",
    ]), encoding="utf-8")
    (work / "renderer-under-test.inc").write_text(
        method(renderer, "- (void)bureauApplyNativeVideoGeometry"), encoding="utf-8")
    (work / "keyboard-under-test.inc").write_text(
        method(session, "static BOOL BureauClavierAncre("), encoding="utf-8")
    executable = work / "test-video-geometry"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                    "-framework", "Foundation", "-framework", "CoreMedia", "-framework", "QuartzCore",
                    "-framework", "AVFoundation", "-framework", "CoreGraphics", "-I", str(work),
                    str(root / "BuildScripts/Tests/video-geometry.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
