"""Materialize declared rules_js npm store directories without following links."""

load("@aspect_rules_js//js:providers.bzl", "JsInfo")
load("@aspect_rules_js//npm:providers.bzl", "NpmPackageStoreInfo")

SwcWorkerToolInfo = provider(fields = ["tree", "node", "script"])

def _swc_worker_tool_impl(ctx):
    if JsInfo not in ctx.attr.swc_core:
        fail("swc_core must be an npm_link_all_packages() target providing JsInfo")
    stores = ctx.attr.swc_core[JsInfo].npm_package_store_infos.to_list()
    if len(stores) > 1 or (stores and stores[0].package != "@swc/core"):
        fail("swc_core must link one @swc/core npm store, got %s" % [store.package for store in stores])
    info = stores[0] if stores else None
    cpu = ctx.var.get("TARGET_CPU")
    if cpu not in ["aarch64", "x86_64", "darwin_arm64", "darwin_x86_64"]:
        fail("swc_worker currently supports only macOS arm64 and x64 exec platforms, got %s" % cpu)
    native_package = "@swc/core-darwin-" + ("arm64" if cpu in ["aarch64", "darwin_arm64"] else "x64")
    directories = {}
    files = info.transitive_files.to_list() if info else ctx.attr.swc_core[JsInfo].npm_sources.to_list()
    for file in files:
        if not file.is_directory:
            continue
        if "/node_modules/.aspect_rules_js/" not in file.path:
            fail("unsupported npm package directory: %s" % file.path)
        package = file.path.rsplit("/node_modules/", 1)[-1]
        if package == file.path or ".." in package.split("/") or package.startswith("/") or not package:
            fail("invalid npm package directory: %s" % file.path)
        if package.startswith("@swc/core-") and package != native_package:
            continue
        if not info and package not in ["@swc/core", native_package, "@swc/counter", "@swc/types"]:
            fail("unexpected physical SWC dependency directory: %s" % file.path)
        if package in directories and directories[package] != file:
            fail("ambiguous npm package: %s" % package)
        directories[package] = file
    if "@swc/core" not in directories:
        fail("missing physical @swc/core store directory")
    if native_package not in directories:
        fail("missing physical native SWC store directory: %s" % native_package)
    if info:
        for dep, aliases in info.ref_deps.items():
            package = dep[NpmPackageStoreInfo].package
            for alias in aliases:
                if alias != package or (package not in directories and not package.startswith("@swc/core-")):
                    fail("npm dependency alias %s needs an explicit physical mapping" % alias)
    elif "@swc/counter" not in directories or "@swc/types" not in directories:
        fail("missing physical SWC npm dependencies")

    tree = ctx.actions.declare_directory(ctx.label.name)
    args = ctx.actions.args()
    args.add(tree.path)
    for package in sorted(directories.keys()):
        args.add(package)
        args.add(directories[package].path)
    ctx.actions.run_shell(
        inputs = depset(direct = directories.values()),
        outputs = [tree],
        arguments = [args],
        command = """set -eu
out="$1"
shift
while test "$#" -gt 0; do
    package="$1"
    src="$2"
    shift 2
    if test -L "$src" || test ! -d "$src" || /usr/bin/find -P "$src" -type l | /usr/bin/grep -q .; then
        echo "refusing symlinked npm store directory: $src" >&2
        exit 1
    fi
    dest="$out/node_modules/$package"
    /bin/mkdir -p "${dest%/*}"
    /bin/cp -cR "$src" "$dest"
done
""",
        mnemonic = "StageSwcWorkerNpm",
        execution_requirements = {
            "requires-darwin-clone-private-staging": "1",
            "no-cache": "1",
        },
    )
    nodeinfo = ctx.toolchains["@rules_nodejs//nodejs:toolchain_type"].nodeinfo
    if not nodeinfo.node or nodeinfo.node.is_directory:
        fail("SWC worker requires an individual Node toolchain executable")
    tool_root = ctx.label.name + "_worker_tools"
    node = ctx.actions.declare_file(tool_root + "/bin/node")
    script = ctx.actions.declare_file(tool_root + "/worker.js")
    ctx.actions.run_shell(
        inputs = [nodeinfo.node, ctx.file._worker_script],
        outputs = [node, script],
        arguments = [nodeinfo.node.path, node.path, ctx.file._worker_script.path, script.path],
        command = 'set -eu; test ! -L "$1"; test ! -L "$3"; mkdir -p "${2%/*}"; cp -c "$1" "$2"; chmod +x "$2"; cp -c "$3" "$4"',
        mnemonic = "StageSwcWorkerRuntime",
        execution_requirements = {
            "requires-darwin-clone-private-staging": "1",
            "no-cache": "1",
        },
    )
    return [
        DefaultInfo(files = depset([tree, node, script])),
        SwcWorkerToolInfo(tree = tree, node = node, script = script),
    ]

swc_worker_tool = rule(
    implementation = _swc_worker_tool_impl,
    attrs = {
        "swc_core": attr.label(mandatory = True),
        "_worker_script": attr.label(default = Label("@aspect_rules_swc//swc/private:swc_worker.js"), allow_single_file = True),
    },
    toolchains = ["@rules_nodejs//nodejs:toolchain_type"],
)
