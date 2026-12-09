"""Vérifie le catalogue natif de production sans UIKit sur le runner macOS."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
host = (root / "AccioPC/Donnees/AccioHost.m").read_text(encoding="utf-8")
hint = host[host.index("- (BOOL)usesNativeTransport {"):host.index("- (NSUInteger)hash {")]
helper = (root / "AccioPC/Network/ConnectionHelper.m").read_text(encoding="utf-8")
helper = helper[helper.index("@implementation ConnectionHelper"):]
response = (root / "AccioPC/Network/AppListResponse.m").read_text(encoding="utf-8")
initializer = response[response.index("- (instancetype)initWithAppList:"):response.index("- (NSSet*) getAppList")]
discovery = (root / "AccioPC/Network/DiscoveryWorker.m").read_text(encoding="utf-8")
addresses = discovery[discovery.index('+ (void)bureauLearnNativeRouteForHost:'):discovery.index('- (NSArray*) getHostAddressList')]
discovery = discovery[discovery.index("- (void)discoverNativeRoute {"):discovery.index("@end", discovery.index("- (void)discoverNativeRoute {"))]
utils = (root / "AccioPC/Utility/BureauServices.m").read_text(encoding="utf-8")
transport = utils[utils.index("NSData *BureauNativePin("):utils.index("static NSTimeInterval BureauCanalNow(")]
with tempfile.TemporaryDirectory(prefix="accio-catalogue-") as temporary:
    work = Path(temporary)
    (work / "catalogue-under-test.inc").write_text(
        "@implementation AccioHost\n" + hint + "@end\n"
        "@implementation AppListResponse { NSMutableSet *_appList; }\n" + initializer +
        "- (NSSet *)getAppList { return _appList; }\n"
        "- (BOOL)isStatusOk { return self.statusCode == 200; }\n@end\n" + transport + helper +
        "\n@implementation DiscoveryWorker\n" + addresses + discovery + "@end\n",
        encoding="utf-8")
    executable = work / "test-catalogue"
    subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                    "-framework", "Foundation", "-I", str(work),
                    str(root / "BuildScripts/Tests/catalogue.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
