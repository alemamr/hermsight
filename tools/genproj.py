#!/usr/bin/env python3
"""Writes Hermsight.xcodeproj.

Folders are synchronized groups, so new source files need no project edit. Run this after changing a target, a build
setting or a scheme below.
"""
import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "Hermsight.xcodeproj"
ALL = 2147483647  # every build action
APP_ID = "app.hermsight.ios"  # tools/set-id.sh changes this
objects = {}


def uid(name):
    """The same name always gets the same id, so regenerating changes nothing that didn't change."""
    return hashlib.md5(name.encode()).hexdigest()[:24].upper()


def add(key, isa, /, **fields):
    objects[uid(key)] = {"isa": isa, **fields}
    return uid(key)


def plist(v):
    if isinstance(v, list):
        return "(" + ", ".join(plist(x) for x in v) + ")"
    if isinstance(v, dict):
        return "{" + " ".join(f"{k} = {plist(x)};" for k, x in v.items()) + "}"
    s = str(v)
    if s and all(c.isalnum() or c in "._/" for c in s):
        return s
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


# Build settings

BASE = {
    "IPHONEOS_DEPLOYMENT_TARGET": "26.0",
    "SDKROOT": "iphoneos",
    "SWIFT_VERSION": "6.0",
    "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
    "SWIFT_APPROACHABLE_CONCURRENCY": "YES",
    "TARGETED_DEVICE_FAMILY": "1,2",
    "CODE_SIGN_STYLE": "Automatic",
    "MARKETING_VERSION": "1.0",
    "CURRENT_PROJECT_VERSION": "1",
    "GENERATE_INFOPLIST_FILE": "YES",
    "CLANG_ENABLE_MODULES": "YES",
    "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "ENABLE_PREVIEWS": "YES",
    "SWIFT_EMIT_LOC_STRINGS": "YES",
    "STRING_CATALOG_GENERATE_SYMBOLS": "YES",
    "CLANG_WARN_DOCUMENTATION_COMMENTS": "YES",
    "GCC_WARN_ABOUT_RETURN_TYPE": "YES_ERROR",
}
OPTIMIZED = {
    "SWIFT_OPTIMIZATION_LEVEL": "-O",
    "SWIFT_COMPILATION_MODE": "wholemodule",
    "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
}
CONFIGURATIONS = {
    "Debug": {
        "ONLY_ACTIVE_ARCH": "YES",
        "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG",
        "ENABLE_TESTABILITY": "YES",
        "DEBUG_INFORMATION_FORMAT": "dwarf",
        "GCC_OPTIMIZATION_LEVEL": "0",
    },
    "Sideload": {**OPTIMIZED, "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "SIDELOAD"},
    "TestFlight": {**OPTIMIZED, "VALIDATE_PRODUCT": "YES"},
    "Release": {**OPTIMIZED, "VALIDATE_PRODUCT": "YES"},
}
PORTRAIT = "UIInterfaceOrientationPortrait"
LANDSCAPE = "UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"


def info(**keys):
    return {"INFOPLIST_KEY_" + k: v for k, v in keys.items()}


APP = {
    "PRODUCT_BUNDLE_IDENTIFIER": APP_ID,
    "PRODUCT_NAME": "Hermsight",
    "INFOPLIST_FILE": "Config/App-Info.plist",
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
    "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
    **info(
        CFBundleDisplayName="Hermsight",
        LSApplicationCategoryType="public.app-category.productivity",
        UIApplicationSceneManifest_Generation="YES",
        UIApplicationSupportsIndirectInputEvents="YES",
        UILaunchScreen_Generation="YES",
        UISupportedInterfaceOrientations_iPhone=f"{PORTRAIT} {LANDSCAPE}",
        UISupportedInterfaceOrientations_iPad=f"{PORTRAIT} {PORTRAIT}UpsideDown {LANDSCAPE}",
        NSFaceIDUsageDescription="Face ID keeps your Hermes chats private.",
        NSMicrophoneUsageDescription="The microphone is used when you dictate a message or talk with Hermes. What you say becomes text on your iPhone, or on your own computer if you choose that.",
        NSSpeechRecognitionUsageDescription="What you say is turned into text for your message.",
        NSCameraUsageDescription="Scan the code on your computer, or take a photo to send to Hermes.",
        NSPhotoLibraryAddUsageDescription="Saves a picture Hermes made to your photos, when you choose Save Image.",
        NSLocalNetworkUsageDescription="Hermsight connects to Hermes on your own computer.",
    ),
}


def extension(name, **more):
    return {
        "PRODUCT_BUNDLE_IDENTIFIER": f"{APP_ID}.{name.lower()}",
        "PRODUCT_NAME": f"Hermsight{name}",
        "INFOPLIST_FILE": f"Config/{name}-Info.plist",
        "SKIP_INSTALL": "YES",
        "CODE_SIGN_ENTITLEMENTS": "Config/Widgets.entitlements",
        "LD_RUNPATH_SEARCH_PATHS": [
            "$(inherited)", "@executable_path/Frameworks", "@executable_path/../../Frameworks",
        ],
        "APPLICATION_EXTENSION_API_ONLY": "YES",
        **info(CFBundleDisplayName="Hermsight"),
        **more,
    }


NONISOLATED = {"SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated"}
UI_TESTS = {
    "PRODUCT_BUNDLE_IDENTIFIER": APP_ID + ".uitests",
    "PRODUCT_NAME": "HermsightUITests",
    "TEST_TARGET_NAME": "Hermsight",
    **NONISOLATED,
}


def configurations(key, settings):
    ids = []
    for name, extra in CONFIGURATIONS.items():
        s = dict(settings)
        if key == "a":
            kind = "Sideload" if name in ("Debug", "Sideload") else "Store"
            s["CODE_SIGN_ENTITLEMENTS"] = f"Config/{kind}.entitlements"
        if key == "p":
            s = {**BASE, **extra}
        base = {"baseConfigurationReference": uid("fSigning.xcconfig")} if key == "p" else {}
        ids.append(add(key + name, "XCBuildConfiguration", buildSettings=s, name=name, **base))
    return add(
        key + "cl", "XCConfigurationList", buildConfigurations=ids, defaultConfigurationIsVisible=0,
        defaultConfigurationName="Release")


# Targets: key, name, product kind, product file, its type, folders, settings, whether it uses HermsightKit

KIND = "com.apple.product-type."
TARGETS = [
    ("a", "Hermsight", "application", "Hermsight.app", "wrapper.application", ["App", "Shared"], APP, True),
    ("w", "HermsightWidgets", "app-extension", "HermsightWidgets.appex", "wrapper.app-extension",
     ["Widgets", "Shared"], extension("Widgets"), True),
    ("s", "HermsightShare", "app-extension", "HermsightShare.appex", "wrapper.app-extension",
     ["Share", "Shared"], extension("Share"), True),
    ("n", "HermsightNotify", "app-extension", "HermsightNotify.appex", "wrapper.app-extension",
     ["Notify", "Shared"], extension("Notify", **NONISOLATED), True),
    ("u", "HermsightUITests", "bundle.ui-testing", "HermsightUITests.xctest", "wrapper.cfbundle",
     ["UITests"], UI_TESTS, False),
]
DEPENDENCIES = {"a": ["w", "s", "n"], "u": ["a"]}
NAMES = {key: name for key, name, *_ in TARGETS}
FOLDERS = ["App", "Widgets", "Share", "Notify", "Shared", "UITests"]
CONFIG_FILES = [
    "App-Info.plist", "Widgets-Info.plist", "Share-Info.plist", "Notify-Info.plist", "Store.entitlements",
    "Sideload.entitlements", "Widgets.entitlements", "Signing.xcconfig",
]


def write_project():
    for f in FOLDERS:
        add("g" + f, "PBXFileSystemSynchronizedRootGroup", path=f, sourceTree="<group>")
    config = [
        add("f" + f, "PBXFileReference", lastKnownFileType="text.xcconfig" if f.endswith(".xcconfig") else "text",
            path=f, sourceTree="<group>")
        for f in CONFIG_FILES
    ]
    add("gConfig", "PBXGroup", children=config, path="Config", sourceTree="<group>")
    add("kitref", "PBXFileReference", lastKnownFileType="wrapper", path="HermsightKit", sourceTree="<group>")
    add("pkg", "XCLocalSwiftPackageReference", relativePath="HermsightKit")

    embedded = []
    for key, name, kind, product, file_type, folders, settings, uses_kit in TARGETS:
        add(
            key + "prod", "PBXFileReference", explicitFileType=file_type, includeInIndex=0, path=product,
            sourceTree="BUILT_PRODUCTS_DIR")
        frameworks = []
        kit = []
        if uses_kit:
            kit = [add(key + "dep", "XCSwiftPackageProductDependency", productName="HermsightKit", package=uid("pkg"))]
            frameworks = [add(key + "kit", "PBXBuildFile", productRef=kit[0])]
        if kind == "app-extension":
            embedded.append(
                add(key + "embed", "PBXBuildFile", fileRef=uid(key + "prod"),
                    settings={"ATTRIBUTES": ["RemoveHeadersOnCopy"]}))
        phases = [
            add(key + "src", "PBXSourcesBuildPhase", buildActionMask=ALL, files=[],
                runOnlyForDeploymentPostprocessing=0),
            add(key + "fw", "PBXFrameworksBuildPhase", buildActionMask=ALL, files=frameworks,
                runOnlyForDeploymentPostprocessing=0),
            add(key + "res", "PBXResourcesBuildPhase", buildActionMask=ALL, files=[],
                runOnlyForDeploymentPostprocessing=0),
        ]
        if key == "a":
            phases.append(uid("embed"))
        needs = []
        for other in DEPENDENCIES.get(key, []):
            proxy = add(
                f"{key}{other}proxy", "PBXContainerItemProxy", containerPortal=uid("proj"), proxyType=1,
                remoteGlobalIDString=uid(other + "t"), remoteInfo=NAMES[other])
            needs.append(
                add(f"{key}{other}need", "PBXTargetDependency", target=uid(other + "t"), targetProxy=proxy))
        target = dict(
            buildConfigurationList=configurations(key, settings), buildPhases=phases, buildRules=[],
            dependencies=needs, fileSystemSynchronizedGroups=[uid("g" + f) for f in folders], name=name,
            productName=name, productReference=uid(key + "prod"), productType=KIND + kind)
        if kit:
            target["packageProductDependencies"] = kit
        add(key + "t", "PBXNativeTarget", **target)

    add(
        "embed", "PBXCopyFilesBuildPhase", buildActionMask=ALL, dstPath="", dstSubfolderSpec=13, files=embedded,
        name="Embed Extensions", runOnlyForDeploymentPostprocessing=0)
    add(
        "prods", "PBXGroup", children=[uid(key + "prod") for key in NAMES], name="Products", sourceTree="<group>")
    add(
        "main", "PBXGroup", children=[uid("g" + f) for f in FOLDERS] + [uid("gConfig"), uid("kitref"), uid("prods")],
        sourceTree="<group>")
    add(
        "proj", "PBXProject", attributes={"BuildIndependentTargetsInParallel": 1, "LastUpgradeCheck": 2720},
        buildConfigurationList=configurations("p", {}), developmentRegion="en", hasScannedForEncodings=0,
        knownRegions=["en", "Base"], mainGroup=uid("main"), minimizedProjectReferenceProxies=1,
        packageReferences=[uid("pkg")], preferredProjectObjectVersion=77, productRefGroup=uid("prods"),
        projectDirPath="", projectRoot="", targets=[uid(key + "t") for key in NAMES])

    lines = [
        "// !$*UTF8*$!", "{", "\tarchiveVersion = 1;", "\tclasses = {};", "\tobjectVersion = 77;", "\tobjects = {",
        *(f"\t\t{k} = {plist(v)};" for k, v in objects.items()),
        "\t};", f"\trootObject = {uid('proj')};", "}", "",
    ]
    PROJECT.mkdir(exist_ok=True)
    (PROJECT / "project.pbxproj").write_text("\n".join(lines))


def reference(key, product, name):
    return (
        f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid(key + "t")}" '
        f'BuildableName="{product}" BlueprintName="{name}" ReferencedContainer="container:Hermsight.xcodeproj"/>')


def write_scheme(name, run, archive, tests=None):
    app = reference("a", "Hermsight.app", "Hermsight")
    debugger = (
        'selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" '
        'selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB"')
    tested = f"""
      <Testables>
         <TestableReference skipped="NO">
            {reference(tests, NAMES[tests] + ".xctest", NAMES[tests])}
         </TestableReference>
      </Testables>""" if tests else ""
    text = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2720" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            {app}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration="Debug" {debugger} shouldUseLaunchSchemeArgsEnv="YES">{tested}
   </TestAction>
   <LaunchAction buildConfiguration="{run}" {debugger} launchStyle="0">
      <BuildableProductRunnable runnableDebuggingMode="0">
         {app}
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration="{archive}">
      <BuildableProductRunnable runnableDebuggingMode="0">
         {app}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration="{run}"/>
   <ArchiveAction buildConfiguration="{archive}" revealArchiveInOrganizer="YES"/>
</Scheme>
"""
    (PROJECT / "xcshareddata/xcschemes").mkdir(parents=True, exist_ok=True)
    (PROJECT / "xcshareddata/xcschemes" / f"{name}.xcscheme").write_text(text)


if __name__ == "__main__":
    write_project()
    write_scheme("Hermsight", "Debug", "Release")
    write_scheme("Hermsight Sideload", "Sideload", "Sideload")
    write_scheme("Hermsight UI", "Debug", "Release", tests="u")
    write_scheme("Hermsight TestFlight", "TestFlight", "TestFlight")
