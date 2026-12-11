# Writes KiyoDriver.xcodeproj/project.pbxproj. Run: python3 genproj.py
import hashlib, os, re
# Version and build number come from ../version.h, the one source (scripts/check-version.sh checks it).
_vh = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "version.h")).read()
VERSION = re.search(r'#define KIYO_VERSION "([0-9]+\.[0-9]+\.[0-9]+)"', _vh).group(1)
BUILD = re.search(r'#define KIYO_BUILD ([0-9]+)', _vh).group(1)
def i(n): return hashlib.md5(n.encode()).hexdigest()[:24].upper()
HOST, EXT = "io.github.kiyoctl.KiyoDriver", "io.github.kiyoctl.KiyoDriver.Camera"
common = f'''ALWAYS_SEARCH_USER_PATHS = NO; CLANG_ENABLE_MODULES = YES; CODE_SIGN_STYLE = Automatic;
CURRENT_PROJECT_VERSION = {BUILD}; MARKETING_VERSION = {VERSION}; MACOSX_DEPLOYMENT_TARGET = 14.0; SDKROOT = macosx;
SWIFT_VERSION = 5.0; ENABLE_HARDENED_RUNTIME = YES; GENERATE_INFOPLIST_FILE = NO;'''
def cfg(name, extra): return f'{i(name)} = {{isa = XCBuildConfiguration; buildSettings = {{{extra}}}; name = Release;}};'
host = f'''CODE_SIGN_ENTITLEMENTS = Host/Host.entitlements; INFOPLIST_FILE = Host/Info.plist;
PRODUCT_BUNDLE_IDENTIFIER = {HOST}; PRODUCT_NAME = KiyoDriver;
LD_RUNPATH_SEARCH_PATHS = "@executable_path/../Frameworks";
SWIFT_OBJC_BRIDGING_HEADER = Host/Gamer-Bridge.h; HEADER_SEARCH_PATHS = "$(SRCROOT)/..";'''
ext = f'''CODE_SIGN_ENTITLEMENTS = Camera/Camera.entitlements; INFOPLIST_FILE = Camera/Info.plist;
PRODUCT_BUNDLE_IDENTIFIER = {EXT}; PRODUCT_NAME = "$(PRODUCT_BUNDLE_IDENTIFIER)";
LD_RUNPATH_SEARCH_PATHS = "@executable_path/../Frameworks";'''
files = [("Host/main.swift","hm"),("Camera/main.swift","cm"),("Camera/Provider.swift","cp"),("Camera/Effects.swift","ce"),("Shared/FXSettings.swift","fs"),("Host/Studio.swift","hs"),("Host/Theme.swift","ht"),("Host/FXLink.swift","hl"),("Host/Coach.swift","hc"),("Host/Gallery.swift","hg"),("Camera/Media.swift","cx"),("Camera/Looks.swift","cl"),("Host/Caps.swift","hk"),("Shared/SelfCheck.swift","sc"),("Host/Terms.swift","hx"),("Host/CamTest.swift","hn"),("Host/Check.swift","hz"),("Host/CheckSignals.swift","hy"),("Host/Updates.swift","hu"),("Camera/AgeModel.swift","ca"),("Camera/AgeWeights.swift","cw"),("Host/Layout.swift","hL"),("Shared/CubeLUT.swift","cu"),("Camera/Lut.swift","cL"),("Host/Intents.swift","hv"),("Host/Stealth.swift","he"),("Host/Gamer.swift","hG")]
refs = f'{i("refgc")} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.c.c; path = "../gamer.c"; sourceTree = "<group>";}};\n{i("bfgc")} = {{isa = PBXBuildFile; fileRef = {i("refgc")};}};\n' + "".join(f'{i("ref"+k)} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{p}"; sourceTree = "<group>";}};\n' for p,k in files) + f'{i("bffsH")} = {{isa = PBXBuildFile; fileRef = {i("reffs")};}};\n' + f'{i("bfscH")} = {{isa = PBXBuildFile; fileRef = {i("refsc")};}};\n' + f'{i("bfcuH")} = {{isa = PBXBuildFile; fileRef = {i("refcu")};}};\n'
FT = {"icns": "image.icns", ".car": "file", ".png": "image.png"}
res = [("Host/AppIcon.icns","hi"),("Camera/AppIcon.icns","ci"),("Host/Assets.car","ha"),("Host/Logo.png","lg")]
refs += "".join(f'{i("ref"+k)} = {{isa = PBXFileReference; lastKnownFileType = {FT[p[-4:]]}; path = "{p}"; sourceTree = "<group>";}};\n' for p,k in res)
bfs = "".join(f'{i("bf"+k)} = {{isa = PBXBuildFile; fileRef = {i("ref"+k)};}};\n' for p,k in res) + "".join(f'{i("bf"+k)} = {{isa = PBXBuildFile; fileRef = {i("ref"+k)};}};\n' for p,k in files)
out = f'''// !$*UTF8*$!
{{archiveVersion = 1; classes = {{}}; objectVersion = 56; objects = {{
{refs}{bfs}
{i("prodH")} = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = KiyoDriver.app; sourceTree = BUILT_PRODUCTS_DIR;}};
{i("prodE")} = {{isa = PBXFileReference; explicitFileType = "wrapper.system-extension"; includeInIndex = 0; path = {EXT}.systemextension; sourceTree = BUILT_PRODUCTS_DIR;}};
{i("bfEmbed")} = {{isa = PBXBuildFile; fileRef = {i("prodE")}; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, );}};}};
{i("grpMain")} = {{isa = PBXGroup; children = ({i("refhm")}, {i("refcm")}, {i("refcp")}, {i("refce")}, {i("reffs")}, {i("refhs")}, {i("refht")}, {i("refhl")}, {i("refhc")}, {i("refhg")}, {i("refcx")}, {i("refcl")}, {i("refhk")}, {i("refsc")}, {i("refhx")}, {i("refhn")}, {i("refhz")}, {i("refhy")}, {i("refhu")}, {i("refca")}, {i("refcw")}, {i("refhL")}, {i("refcu")}, {i("refcL")}, {i("refhv")}, {i("refhe")}, {i("refhG")}, {i("refgc")}, {i("refhi")}, {i("refci")}, {i("refha")}, {i("reflg")}, {i("grpProd")}, ); sourceTree = "<group>";}};
{i("grpProd")} = {{isa = PBXGroup; children = ({i("prodH")}, {i("prodE")}, ); name = Products; sourceTree = "<group>";}};
{i("srcH")} = {{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({i("bfhm")}, {i("bfhs")}, {i("bfht")}, {i("bfhl")}, {i("bfhc")}, {i("bfhg")}, {i("bfhk")}, {i("bfhx")}, {i("bfhn")}, {i("bfhz")}, {i("bfhy")}, {i("bffsH")}, {i("bfscH")}, {i("bfcuH")}, {i("bfhu")}, {i("bfhL")}, {i("bfhv")}, {i("bfhe")}, {i("bfhG")}, {i("bfgc")}, ); runOnlyForDeploymentPostprocessing = 0;}};
{i("srcE")} = {{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({i("bfcm")}, {i("bfcp")}, {i("bfce")}, {i("bfcx")}, {i("bfcl")}, {i("bffs")}, {i("bfsc")}, {i("bfca")}, {i("bfcw")}, {i("bfcu")}, {i("bfcL")}, ); runOnlyForDeploymentPostprocessing = 0;}};
{i("resH")} = {{isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({i("bfhi")}, {i("bfha")}, {i("bflg")}, ); runOnlyForDeploymentPostprocessing = 0;}};
{i("resE")} = {{isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({i("bfci")}, ); runOnlyForDeploymentPostprocessing = 0;}};
{i("fwH")} = {{isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;}};
{i("fwE")} = {{isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;}};
{i("embed")} = {{isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = "$(CONTENTS_FOLDER_PATH)/Library/SystemExtensions"; dstSubfolderSpec = 16; files = ({i("bfEmbed")}, ); name = "Embed System Extensions"; runOnlyForDeploymentPostprocessing = 0;}};
{i("proxy")} = {{isa = PBXContainerItemProxy; containerPortal = {i("proj")}; proxyType = 1; remoteGlobalIDString = {i("tgtE")}; remoteInfo = Camera;}};
{i("dep")} = {{isa = PBXTargetDependency; target = {i("tgtE")}; targetProxy = {i("proxy")};}};
{i("tgtH")} = {{isa = PBXNativeTarget; buildConfigurationList = {i("clH")}; buildPhases = ({i("srcH")}, {i("fwH")}, {i("resH")}, {i("embed")}, ); buildRules = (); dependencies = ({i("dep")}, ); name = KiyoDriver; productName = KiyoDriver; productReference = {i("prodH")}; productType = "com.apple.product-type.application";}};
{i("tgtE")} = {{isa = PBXNativeTarget; buildConfigurationList = {i("clE")}; buildPhases = ({i("srcE")}, {i("fwE")}, {i("resE")}, ); buildRules = (); dependencies = (); name = Camera; productName = Camera; productReference = {i("prodE")}; productType = "com.apple.product-type.system-extension";}};
{i("proj")} = {{isa = PBXProject; attributes = {{LastUpgradeCheck = 1600;}}; buildConfigurationList = {i("clP")}; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base, ); mainGroup = {i("grpMain")}; productRefGroup = {i("grpProd")}; projectDirPath = ""; projectRoot = ""; targets = ({i("tgtH")}, {i("tgtE")}, );}};
{cfg("cfgP", common)}
{cfg("cfgH", host)}
{cfg("cfgE", ext)}
{i("clP")} = {{isa = XCConfigurationList; buildConfigurations = ({i("cfgP")}, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}};
{i("clH")} = {{isa = XCConfigurationList; buildConfigurations = ({i("cfgH")}, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}};
{i("clE")} = {{isa = XCConfigurationList; buildConfigurations = ({i("cfgE")}, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}};
}}; rootObject = {i("proj")};}}
'''
os.makedirs("KiyoDriver.xcodeproj", exist_ok=True)
open("KiyoDriver.xcodeproj/project.pbxproj","w").write(out)
