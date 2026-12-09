"""Vérifie les formats réels du QR et du code manuel sur macOS."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
source = (root / "AccioPC/ViewControllers/MainFrameViewController.m").read_text(encoding="utf-8")
parser = source[source.index('static NSString *const BureauBase32Alphabet'):source.index('#pragma mark Scanner')]
header = (root / "AccioPC/Utility/BureauAssociation.h").read_text(encoding="utf-8")
header = header[header.index('@interface BureauAssociation'):header.index('// Full-screen camera')]
utils = (root / "AccioPC/Utility/BureauServices.m").read_text(encoding="utf-8")
hex_parser = utils[utils.index('+ (NSData*) hexToBytes:'):utils.index('+ (NSString*) bytesToHex:')]
with tempfile.TemporaryDirectory(prefix="accio-association-") as temporary:
    work = Path(temporary)
    (work / "association-under-test.inc").write_text(header + '\n@implementation Utils\n' + hex_parser +
        '+ (NSString *)addressAndPortToAddressPortString:(NSString *)address port:(unsigned short)port {\n'
        'return [NSString stringWithFormat:@"%@:%u", address, port]; }\n@end\n' + parser, encoding="utf-8")
    executable = work / "test-association"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                    "-framework", "Foundation", "-I", str(work),
                    str(root / "BuildScripts/Tests/association.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
