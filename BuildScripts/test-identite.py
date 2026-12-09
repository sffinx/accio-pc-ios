"""Crée une identité TLS neuve avec le code de l'appli et la contrôle avec OpenSSL."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
openssl = Path(subprocess.check_output(["brew", "--prefix", "openssl@3"], text=True).strip())
with tempfile.TemporaryDirectory(prefix="accio-identite-") as temporary:
    executable = Path(temporary) / "test-identite"
    subprocess.run(["clang", "-fobjc-arc", "-fblocks", "-Wall", "-Wextra", "-Werror",
                    "-I", str(root / "AccioPC/Crypto"), "-I", str(root / "AccioPC/Utility"),
                    "-I", str(openssl / "include"), "-L", str(openssl / "lib"), "-lssl", "-lcrypto",
                    "-framework", "Foundation", "-framework", "Security",
                    str(root / "BuildScripts/Tests/identite.m"), str(root / "AccioPC/Crypto/AccioIdentite.m"),
                    str(root / "AccioPC/Utility/Journal.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=60)
