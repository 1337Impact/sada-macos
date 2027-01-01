#!/usr/bin/env python3
"""Generates a clean Sada.xcodeproj with macOS App + XCUITest targets and shared scheme."""

import hashlib
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJ_DIR = ROOT / "Sada.xcodeproj"
SCHEMES_DIR = PROJ_DIR / "xcshareddata" / "xcschemes"


def uid(seed: str) -> str:
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


def collect_swift_files(rel_dir: str) -> list[str]:
    base = ROOT / rel_dir
    return sorted(str(p.relative_to(ROOT)) for p in base.rglob("*.swift"))


def read_env(path: Path) -> dict[str, str]:
    values = {}
    if path.exists():
        for line in path.read_text().splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                key, value = line.split("=", 1)
                values[key.strip()] = value.strip().strip('"')
    return values


def load_build_config() -> dict[str, str]:
    """Shared defaults from scripts/config.env, overridden by git-ignored scripts/signing.local.env."""
    config = {"SIGNING_IDENTITY": "", "SIGNING_TEAM": ""}
    config.update(read_env(ROOT / "scripts/config.env"))
    config.update(read_env(ROOT / "scripts/signing.local.env"))
    if config["SIGNING_IDENTITY"] and not config["SIGNING_TEAM"]:
        raise SystemExit("SIGNING_TEAM is required when SIGNING_IDENTITY is set (scripts/signing.local.env).")
    if not config["SIGNING_IDENTITY"]:
        print("warning: no SIGNING_IDENTITY in scripts/signing.local.env; Xcode builds will be ad-hoc signed.")
        config["SIGNING_IDENTITY"] = "-"
    return config


def main() -> None:
    signing = load_build_config()
    bundle_id = signing["BUNDLE_ID"]
    core_files = collect_swift_files("Sources/SadaCore")
    app_files = collect_swift_files("Sources/SadaApp")
    ui_test_files = collect_swift_files("UITests")

    # Stable deterministic object IDs
    ids = {
        "project": uid("project"),
        "main_group": uid("main_group"),
        "products_group": uid("products_group"),
        "sources_group": uid("sources_group"),
        "uitests_group": uid("uitests_group"),
        "resources_group": uid("resources_group"),
        "app_product": uid("app_product"),
        "uitest_product": uid("uitest_product"),
        "app_target": uid("app_target"),
        "uitest_target": uid("uitest_target"),
        "app_sources_phase": uid("app_sources_phase"),
        "app_frameworks_phase": uid("app_frameworks_phase"),
        "app_resources_phase": uid("app_resources_phase"),
        "uitest_sources_phase": uid("uitest_sources_phase"),
        "uitest_frameworks_phase": uid("uitest_frameworks_phase"),
        "uitest_dep": uid("uitest_dep"),
        "uitest_proxy": uid("uitest_proxy"),
        "proj_cfg_list": uid("proj_cfg_list"),
        "proj_debug": uid("proj_debug"),
        "proj_release": uid("proj_release"),
        "app_cfg_list": uid("app_cfg_list"),
        "app_debug": uid("app_debug"),
        "app_release": uid("app_release"),
        "uitest_cfg_list": uid("uitest_cfg_list"),
        "uitest_debug": uid("uitest_debug"),
        "uitest_release": uid("uitest_release"),
        "info_plist_ref": uid("Resources/Info.plist"),
    }

    file_refs = []
    build_files = []
    app_source_build_ids = []
    uitest_source_build_ids = []
    source_ref_ids = []
    uitest_ref_ids = []

    for rel in core_files + app_files:
        f_id = uid(f"file:{rel}")
        b_id = uid(f"build:app:{rel}")
        name = Path(rel).name
        file_refs.append(
            f'\t\t{f_id} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "{name}"; path = "{rel}"; sourceTree = SOURCE_ROOT; }};'
        )
        build_files.append(
            f'\t\t{b_id} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {f_id} /* {name} */; }};'
        )
        app_source_build_ids.append((b_id, name))
        source_ref_ids.append((f_id, name))

    for rel in ui_test_files:
        f_id = uid(f"file:{rel}")
        b_id = uid(f"build:uitest:{rel}")
        name = Path(rel).name
        file_refs.append(
            f'\t\t{f_id} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "{name}"; path = "{rel}"; sourceTree = SOURCE_ROOT; }};'
        )
        build_files.append(
            f'\t\t{b_id} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {f_id} /* {name} */; }};'
        )
        uitest_source_build_ids.append((b_id, name))
        uitest_ref_ids.append((f_id, name))

    # Info.plist ref
    file_refs.append(
        f'\t\t{ids["info_plist_ref"]} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = Resources/Info.plist; sourceTree = SOURCE_ROOT; }};'
    )
    # Product refs
    file_refs.append(
        f'\t\t{ids["app_product"]} /* Sada.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = Sada.app; sourceTree = BUILT_PRODUCTS_DIR; }};'
    )
    file_refs.append(
        f'\t\t{ids["uitest_product"]} /* SadaUITests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = SadaUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};'
    )

    pbxproj = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
{chr(10).join(build_files)}
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
\t\t{ids["uitest_proxy"]} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {ids["project"]} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {ids["app_target"]};
\t\t\tremoteInfo = Sada;
\t\t}};
/* End PBXContainerItemProxy section */

/* Begin PBXFileReference section */
{chr(10).join(file_refs)}
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{ids["app_frameworks_phase"]} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ids["uitest_frameworks_phase"]} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{ids["main_group"]} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{ids["sources_group"]} /* Sources */,
\t\t\t\t{ids["uitests_group"]} /* UITests */,
\t\t\t\t{ids["resources_group"]} /* Resources */,
\t\t\t\t{ids["products_group"]} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ids["sources_group"]} /* Sources */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{chr(10).join(f'\t\t\t\t{fid} /* {name} */,' for fid, name in source_ref_ids)}
\t\t\t);
\t\t\tname = Sources;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ids["uitests_group"]} /* UITests */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{chr(10).join(f'\t\t\t\t{fid} /* {name} */,' for fid, name in uitest_ref_ids)}
\t\t\t);
\t\t\tname = UITests;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ids["resources_group"]} /* Resources */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{ids["info_plist_ref"]} /* Info.plist */,
\t\t\t);
\t\t\tname = Resources;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ids["products_group"]} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{ids["app_product"]} /* Sada.app */,
\t\t\t\t{ids["uitest_product"]} /* SadaUITests.xctest */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{ids["app_target"]} /* Sada */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ids["app_cfg_list"]} /* Build configuration list for PBXNativeTarget "Sada" */;
\t\t\tbuildPhases = (
\t\t\t\t{ids["app_sources_phase"]} /* Sources */,
\t\t\t\t{ids["app_frameworks_phase"]} /* Frameworks */,
\t\t\t\t{ids["app_resources_phase"]} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = Sada;
\t\t\tproductName = Sada;
\t\t\tproductReference = {ids["app_product"]} /* Sada.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{ids["uitest_target"]} /* SadaUITests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ids["uitest_cfg_list"]} /* Build configuration list for PBXNativeTarget "SadaUITests" */;
\t\t\tbuildPhases = (
\t\t\t\t{ids["uitest_sources_phase"]} /* Sources */,
\t\t\t\t{ids["uitest_frameworks_phase"]} /* Frameworks */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{ids["uitest_dep"]} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = SadaUITests;
\t\t\tproductName = SadaUITests;
\t\t\tproductReference = {ids["uitest_product"]} /* SadaUITests.xctest */;
\t\t\tproductType = "com.apple.product-type.bundle.ui-testing";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{ids["project"]} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 1600;
\t\t\t\tLastUpgradeCheck = 1600;
\t\t\t\tTargetAttributes = {{
\t\t\t\t\t{ids["uitest_target"]} = {{
\t\t\t\t\t\tTestTargetID = {ids["app_target"]};
\t\t\t\t\t}};
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {ids["proj_cfg_list"]} /* Build configuration list for PBXProject "Sada" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = {ids["main_group"]};
\t\t\tproductRefGroup = {ids["products_group"]} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{ids["app_target"]} /* Sada */,
\t\t\t\t{ids["uitest_target"]} /* SadaUITests */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{ids["app_resources_phase"]} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{ids["app_sources_phase"]} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(f'\t\t\t\t{bid} /* {name} in Sources */,' for bid, name in app_source_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ids["uitest_sources_phase"]} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(f'\t\t\t\t{bid} /* {name} in Sources */,' for bid, name in uitest_source_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
\t\t{ids["uitest_dep"]} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {ids["app_target"]} /* Sada */;
\t\t\ttargetProxy = {ids["uitest_proxy"]} /* PBXContainerItemProxy */;
\t\t}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
\t\t{ids["proj_debug"]} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCODE_SIGN_IDENTITY = "{signing["SIGNING_IDENTITY"]}";
\t\t\t\tDEVELOPMENT_TEAM = "{signing["SIGNING_TEAM"]}";
\t\t\t\tCODE_SIGN_STYLE = Manual;
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 14.0;
\t\t\t\tSDKROOT = macosx;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ids["proj_release"]} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCODE_SIGN_IDENTITY = "{signing["SIGNING_IDENTITY"]}";
\t\t\t\tDEVELOPMENT_TEAM = "{signing["SIGNING_TEAM"]}";
\t\t\t\tCODE_SIGN_STYLE = Manual;
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 14.0;
\t\t\t\tSDKROOT = macosx;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{ids["app_debug"]} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tCOMBINE_HIDPI_IMAGES = YES;
\t\t\t\tENABLE_APP_SANDBOX = NO;
\t\t\t\tENABLE_HARDENED_RUNTIME = NO;
\t\t\t\tINFOPLIST_FILE = Resources/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/../Frameworks";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {bundle_id};
\t\t\t\tPRODUCT_NAME = Sada;
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG XCODE_SINGLE_MODULE";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ids["app_release"]} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tCOMBINE_HIDPI_IMAGES = YES;
\t\t\t\tENABLE_APP_SANDBOX = NO;
\t\t\t\tENABLE_HARDENED_RUNTIME = NO;
\t\t\t\tINFOPLIST_FILE = Resources/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/../Frameworks";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {bundle_id};
\t\t\t\tPRODUCT_NAME = Sada;
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = "XCODE_SINGLE_MODULE";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{ids["uitest_debug"]} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {bundle_id}.uitests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTEST_TARGET_NAME = Sada;
\t\t\t\tUSES_XCTRUNNER = YES;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ids["uitest_release"]} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {bundle_id}.uitests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTEST_TARGET_NAME = Sada;
\t\t\t\tUSES_XCTRUNNER = YES;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{ids["proj_cfg_list"]} /* Build configuration list for PBXProject "Sada" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ids["proj_debug"]} /* Debug */,
\t\t\t\t{ids["proj_release"]} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{ids["app_cfg_list"]} /* Build configuration list for PBXNativeTarget "Sada" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ids["app_debug"]} /* Debug */,
\t\t\t\t{ids["app_release"]} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{ids["uitest_cfg_list"]} /* Build configuration list for PBXNativeTarget "SadaUITests" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ids["uitest_debug"]} /* Debug */,
\t\t\t\t{ids["uitest_release"]} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
/* End XCConfigurationList section */
\t}};
\trootObject = {ids["project"]} /* Project object */;
}}
"""

    scheme_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{ids["app_target"]}"
               BuildableName = "Sada.app"
               BlueprintName = "Sada"
               ReferencedContainer = "container:Sada.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference
            skipped = "NO">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{ids["uitest_target"]}"
               BuildableName = "SadaUITests.xctest"
               BlueprintName = "SadaUITests"
               ReferencedContainer = "container:Sada.xcodeproj">
            </BuildableReference>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{ids["app_target"]}"
            BuildableName = "Sada.app"
            BlueprintName = "Sada"
            ReferencedContainer = "container:Sada.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
</Scheme>
"""

    PROJ_DIR.mkdir(parents=True, exist_ok=True)
    SCHEMES_DIR.mkdir(parents=True, exist_ok=True)
    (PROJ_DIR / "project.pbxproj").write_text(pbxproj, encoding="utf-8")
    (SCHEMES_DIR / "Sada.xcscheme").write_text(scheme_xml, encoding="utf-8")
    print(f"Generated {PROJ_DIR} with {len(core_files) + len(app_files)} app sources and {len(ui_test_files)} UI test files.")


if __name__ == "__main__":
    main()
