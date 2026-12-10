"""Exécute le transport ACCIO1 de production sur macOS, avec des identités éphémères."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
utils = (root / "AccioPC/Utility/BureauServices.m").read_text(encoding="utf-8")
# Ces fonctions réelles sont compilées sans UIKit. Seuls le trousseau et l'adresse
# de laboratoire sont fournis par le banc, pas une réécriture du transport.
socket_code = utils[utils.index("static int BureauConnect("):utils.index('#import "BureauCanal.h"')]
channel_code = utils[utils.index('#import "BureauCanal.h"'):]
openssl = Path(subprocess.check_output(["brew", "--prefix", "openssl@3"], text=True).strip())
with tempfile.TemporaryDirectory(prefix="accio-canal-") as temporary:
    work = Path(temporary)
    (work / "canal-under-test.inc").write_text(socket_code + channel_code, encoding="utf-8")
    for who in ("pc", "client"):
        # Le trousseau actuel d’Accio utilise une identité RSA 2048 (Crypto/mkcert.c).
        key = ["-newkey", "rsa:2048"] if who == "client" else [
            "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1"]
        subprocess.run([str(openssl / "bin/openssl"), "req", "-x509", *key, "-noenc", "-days", "1",
                        "-subj", f"/CN=accio-{who}-test", "-keyout", str(work / f"{who}.key"),
                        "-out", str(work / f"{who}.pem")], check=True, capture_output=True)
    # Identités ML-DSA-87 (FIPS 204) de la preuve hybride : l'appli, le PC et un autre PC.
    for who in ("clientpq", "pcpq", "pcpq2"):
        subprocess.run([str(openssl / "bin/openssl"), "req", "-x509", "-newkey", "ml-dsa-87", "-noenc",
                        "-days", "1", "-subj", f"/CN=accio-{who}-test", "-keyout", str(work / f"{who}.key"),
                        "-out", str(work / f"{who}.pem")], check=True, capture_output=True)
    executable = work / "test-canal"
    subprocess.run(["clang", "-fobjc-arc", "-fblocks", "-Wall", "-Wextra", "-Werror",
                    "-framework", "Foundation", "-I", str(work), "-I", str(root / "AccioPC/Utility"),
                    "-I", str(openssl / "include"), "-L", str(openssl / "lib"), "-lssl", "-lcrypto",
                    str(root / "BuildScripts/Tests/canal.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable), str(work)], check=True, timeout=30)
