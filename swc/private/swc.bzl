"Internal implementation details"

load("@aspect_bazel_lib//lib:copy_file.bzl", "copy_file_action")
load("@aspect_bazel_lib//lib:copy_to_bin.bzl", "COPY_FILE_TO_BIN_TOOLCHAINS", "copy_file_to_bin_action")
load("@aspect_bazel_lib//lib:platform_utils.bzl", "platform_utils")
load("@aspect_rules_js//js:libs.bzl", "js_lib_helpers")
load("@aspect_rules_js//js:providers.bzl", "js_info")
load("//swc:providers.bzl", "SwcPluginConfigInfo")
load(":swc_worker_tool.bzl", "SwcWorkerToolInfo")

_attrs = {
    "srcs": attr.label_list(
        doc = "source files, typically .ts files in the source tree",
        allow_files = True,
        mandatory = True,
    ),
    "args": attr.string_list(
        doc = """Additional arguments to pass to swcx cli (NOT swc!).
        
        NB: this is not the same as the CLI arguments for @swc/cli npm package.
        For performance, rules_swc does not call a Node.js program wrapping the swc rust binding.
        Instead, we directly spawn the (somewhat experimental) native Rust binary shipped inside the
        @swc/core npm package, which the swc project calls "swcx"
        Tracking issue for feature parity: https://github.com/swc-project/swc/issues/4017
        """,
    ),
    "source_maps": attr.string(
        doc = """Create source map files for emitted JavaScript files.

        see https://swc.rs/docs/usage/cli#--source-maps--s""",
        values = ["true", "false", "inline", "both"],
        default = "false",
    ),
    "source_root": attr.string(
        doc = """Specify the root path for debuggers to find the reference source code.

        see https://swc.rs/docs/usage/cli#--source-root
        
        If not set, then the directory containing the source file is used.""",
    ),
    "output_dir": attr.bool(
        doc = """Whether to produce a directory output rather than individual files.
        
        If out_dir is also specified, it is used as the name of the output directory.
        Otherwise, the directory is named the same as the target.""",
    ),
    "data": attr.label_list(
        doc = """Runtime dependencies to include in binaries/tests that depend on this target.

Follows the same semantics as `js_library` `data` attribute. See
https://docs.aspect.build/rulesets/aspect_rules_js/docs/js_library#data for more info.
""",
        allow_files = True,
    ),
    "swcrc": attr.label(
        doc = "label of a configuration file for swc, see https://swc.rs/docs/configuration/swcrc",
        allow_single_file = True,
    ),
    "plugins": attr.label_list(
        doc = "swc compilation plugins, created with swc_plugin rule",
        providers = [[DefaultInfo, SwcPluginConfigInfo]],
    ),
    "out_dir": attr.string(
        doc = """With output_dir=False, output files will have this directory prefix.
        
        With output_dir=True, this is the name of the output directory.""",
    ),
    "root_dir": attr.string(
        doc = "a subdirectory under the input package which should be consider the root directory of all the input files",
    ),
    "emit_isolated_dts": attr.bool(
        doc = """Emit .d.ts files instead of .js for TypeScript sources

EXPERIMENTAL: this API is undocumented, experimental and may change without notice
""",
        default = False,
    ),
    "default_ext": attr.string(
        doc = """Default extension for output files.

If a source file does not indicate a specific module type, this extension is used.

If unset, extensions will be determined based on the `js_outs` outputs attribute
or source file extensions.""",
    ),
    "allow_js": attr.bool(
        doc = """Allow JavaScript sources to be transpiled.

If False, only TypeScript sources will be transpiled.""",
        default = True,
    ),
    "copy_srcs_to_bin": attr.bool(
        doc = """Whether to copy srcs to the output tree when the swcrc config is a generated file.

The copy keeps srcs in the same tree as the config, as required by a `jsc.baseUrl`
anchored at the config location, at the cost of one extra action per source file.

Set to False to transpile srcs in place. This is always safe when the config does not
use `jsc.baseUrl`/`jsc.paths`; when it does, the generated config must anchor
`jsc.baseUrl` back at the source tree, e.g. `"../../../../../<package path>"`.""",
        default = True,
    ),
    "experimental_worker_tool": attr.label(
        doc = "Opt in to the clone-private released SWC addon for package-local .ts/.tsx JS or JS/map outputs.",
        cfg = "exec",
        providers = [SwcWorkerToolInfo],
    ),
}

_outputs = {
    "js_outs": attr.output_list(doc = """list of expected JavaScript output files.

There should be one for each entry in srcs."""),
    "map_outs": attr.output_list(doc = """list of expected source map output files.

Can be empty, meaning no source maps should be produced.
If non-empty, there should be one for each entry in srcs."""),
    "dts_outs": attr.output_list(doc = """list of expected TypeScript declaration files.

Can be empty, meaning no dts files should be produced.
If non-empty, there should be one for each entry in srcs."""),
}

_TYPINGS_EXTS = (".d.ts", ".d.mts", ".d.cts")
_JS_EXTS = (".mjs", ".cjs", ".js", ".jsx")
_TS_EXTS = (".ts", ".mts", ".cts", ".tsx")

def _is_ts_src(src):
    return src.endswith(_TS_EXTS)

def _is_typings_src(src):
    return src.endswith(_TYPINGS_EXTS)

def _is_js_src(src):
    return src.endswith(_JS_EXTS)

def _is_supported_src(src, allow_js):
    return _is_ts_src(src) or (allow_js and _is_js_src(src))

def _is_data_src(src):
    return src.endswith(".json")

# TODO: vendored from rules_ts - bazel_lib should provide this?
# https://github.com/aspect-build/rules_ts/blob/v3.2.1/ts/private/ts_lib.bzl#L194-L200
def _relative_to_package(file, ctx, dir_cache):
    """Package-relative path of a File.

    The directory prefix depends only on the file's directory, so it is cached
    in the caller-provided dir_cache since targets commonly have many files in
    the same directory.
    """
    dirname = file.dirname
    prefix = dir_cache.get(dirname)
    if prefix == None:
        # The trailing "/" makes each prefix strip behave exactly as it does on
        # a full file path, e.g. stripping a directory equal to the package to
        # the empty prefix.
        path = dirname + "/" if dirname else ""
        path = path.removeprefix(ctx.bin_dir.path + "/")
        path = path.removeprefix("external/")
        path = path.removeprefix(ctx.label.workspace_name + "/")
        if ctx.label.package:
            path = path.removeprefix(ctx.label.package + "/")
        prefix = path
        dir_cache[dirname] = prefix
    return prefix + file.basename

# TODO: vendored from rules_ts - bazel_lib should provide this?
# https://github.com/aspect-build/rules_ts/blob/v3.2.1/ts/private/ts_lib.bzl#L220-L226
def _to_out_path(f, out_dir, root_dir):
    f = f[f.find(":") + 1:]
    if root_dir:
        f = f.removeprefix(root_dir + "/")
    if out_dir and out_dir != ".":
        f = out_dir + "/" + f
    return f

def _remove_extension(f):
    i = f.rfind(".")
    return f if i <= 0 else f[:-(len(f) - i)]

# Sources with these extensions dictate the output module type.
# Other sources use default_ext (or ".js").
_JS_OUT_EXTS = {
    ".mts": ".mjs",
    ".mjs": ".mjs",
    ".cjs": ".cjs",
    ".cts": ".cjs",
}

_MAP_OUT_EXTS = {
    ".mts": ".mjs.map",
    ".cts": ".cjs.map",
    ".mjs": ".mjs.map",
    ".cjs": ".cjs.map",
}

# Allow customizing the output extension via the declared js_outs.
# See https://github.com/aspect-build/rules_swc/commit/edc6421cf42a7174bcc38e91b0812abd0bfb0f09
# TODO(3.0): remove this feature in favour of standard logic above.
def _match_custom_js_out(js_out, custom_js_outs):
    alt_js_out = None

    # Check if a custom out was requested with a potentially different extension
    no_ext = _remove_extension(js_out)
    for maybe_out in custom_js_outs:
        # Always use an exact match if it exists
        if maybe_out == js_out:
            return js_out

        # Try to match on a potential output with a different extension
        # Initial startswith() check to avoid the expensive _remove_extension()
        if maybe_out.startswith(no_ext) and no_ext == _remove_extension(maybe_out):
            alt_js_out = maybe_out

    # Return the matched custom out if it exists otherwise fallback to the default
    return alt_js_out or js_out

def _to_outs(default_ext, src, source_maps, emit_isolated_dts, allow_js, out_dir, root_dir, custom_js_outs = None):
    """Calculate the output paths for a src, classifying the src only once.

    Args:
        default_ext: output extension for sources whose extension does not dictate one
        src: package-relative path of the source file
        source_maps: value of the source_maps attribute
        emit_isolated_dts: whether .d.ts outputs are produced
        allow_js: whether .js/.mjs/.cjs sources are transpiled
        out_dir: output directory prefix, if any
        root_dir: input directory to strip, if any
        custom_js_outs: declared js_outs that may override the predicted output
            extension, or None if the override feature is inactive. See _swc_impl.

    Returns:
        None if the src is not transpiled, otherwise a (js_out, map_out, dts_out)
        tuple where map_out and dts_out may be None.
    """
    if not _is_supported_src(src, allow_js) or _is_typings_src(src):
        return None

    ext_index = src.rindex(".")
    out_base = _to_out_path(src[:ext_index], out_dir, root_dir)
    src_ext = src[ext_index:]

    js_out = out_base + _JS_OUT_EXTS.get(src_ext, default_ext if default_ext else ".js")

    if custom_js_outs != None:
        js_out = _match_custom_js_out(js_out, custom_js_outs)

    map_out = None
    if source_maps != "false" and source_maps != "inline":
        map_out = out_base + _MAP_OUT_EXTS.get(src_ext, default_ext + ".map")

    dts_out = out_base + ".d.ts" if emit_isolated_dts else None

    return (js_out, map_out, dts_out)

def _calculate_outs(default_ext, srcs, source_maps, emit_isolated_dts, allow_js, out_dir = None, root_dir = None):
    """Calculate js_outs, map_outs and dts_outs in a single pass over srcs."""
    js_outs = []
    map_outs = []
    dts_outs = []
    for f in srcs:
        outs = _to_outs(default_ext, f, source_maps, emit_isolated_dts, allow_js, out_dir, root_dir)
        if not outs:
            continue
        if outs[0] and outs[0] != f:
            js_outs.append(outs[0])
        if outs[1]:
            map_outs.append(outs[1])
        if outs[2]:
            dts_outs.append(outs[2])
    return js_outs, map_outs, dts_outs

def _calculate_source_file(ctx, src_path, dirname_cache):
    """Path from the js output back to the src, for swc --source-file-name.

    Args:
        ctx: the rule context
        src_path: package-relative path of the source file, see _relative_to_package
        dirname_cache: cache of relative prefixes keyed by src directory
    """

    # "." is equivalent to unset: it changes no output paths, see _to_out_path.
    out_dir = ctx.attr.out_dir if ctx.attr.out_dir != "." else ""
    root_dir = ctx.attr.root_dir if ctx.attr.root_dir != "." else ""

    slash = src_path.rfind("/")
    basename = src_path[slash + 1:]
    if not (out_dir or root_dir):
        return basename

    src_pkg = src_path[:slash] if slash != -1 else ""

    # The relative prefix depends only on the src directory; cache it since
    # targets commonly have many srcs in the same directory.
    prefix = dirname_cache.get(src_pkg)
    if prefix == None:
        segments = []

        # out of src subdir
        if src_pkg:
            src_pkg_depth = len(src_pkg.split("/"))
            root_dir_depth = len(root_dir.split("/")) if root_dir else 0
            segments += [".."] * max(0, src_pkg_depth - root_dir_depth)

        # out of the out dir
        if out_dir:
            segments += [".."] * len(out_dir.split("/"))

        # back into the src dir, including into the root_dir
        if src_pkg:
            segments.append(src_pkg)
        prefix = "/".join(segments)
        dirname_cache[src_pkg] = prefix

    return prefix + "/" + basename if prefix else basename

def _json_escape_path(value):
    # Escapes File paths as JSON string content. Under path mapping, the File
    # passed to map_each already has its mapped path.
    if type(value) == "File":
        return json.encode(value.path)[1:-1]
    return value

def _config_json_parts(plugin_cache, plugins, emit_isolated_dts, typescript_parser = False):
    """Returns the rule-supplied swc config as JSON fragments and Files.

    swc only accepts plugin and plugin cache paths inside its JSON config, but
    path mapping (`--experimental_output_paths=strip`) only rewrites the paths of
    Files passed to Args. The returned list is joined by Args.add_joined with
    _json_escape_path, rather than encoded from a dict holding `.path` strings.

    Args:
        plugin_cache: the plugin cache directory, required if there are plugins
        plugins: list of (File, JSON config string) tuples
        emit_isolated_dts: whether to set jsc.experimental.emitIsolatedDts
        typescript_parser: whether to set jsc.parser.syntax to typescript

    Returns:
        list of strings and Files, empty if there is no config
    """

    experimental = []
    if emit_isolated_dts:
        experimental.append(['"emitIsolatedDts":true'])
    if plugins:
        entries = []
        for i, (file, config) in enumerate(plugins):
            entries += ([","] if i else []) + ['["./', file, '",', config, "]"]
        experimental.append(['"cacheRoot":"', plugin_cache, '","plugins":['] + entries + ["]"])

    fields = []
    if typescript_parser:
        fields.append(['"parser":{"syntax":"typescript"}'])
    if experimental:
        fields.append(['"experimental":{'] + _join_json_fields(experimental) + ["}"])
    if not fields:
        return []
    return ['{"jsc":{'] + _join_json_fields(fields) + ["}}"]

def _join_json_fields(fields):
    parts = []
    for i, field in enumerate(fields):
        parts += ([","] if i else []) + field
    return parts

def _config_args(ctx, plugin_cache, plugins, emit_isolated_dts, typescript_parser = False):
    # Rule-supplied config options are passed in a single --config-json since
    # swcx only applies the last --config-json argument.
    args = ctx.actions.args()
    args.add_joined(
        "--config-json",
        _config_json_parts(plugin_cache, plugins, emit_isolated_dts, typescript_parser),
        join_with = "",
        map_each = _json_escape_path,
        expand_directories = False,
    )
    return args

def _swc_action(ctx, swc_binary, execution_requirements, **kwargs):
    ctx.actions.run(
        mnemonic = "SWCCompile",
        progress_message = "Compiling %{label} [swc %{input}]",
        executable = swc_binary,
        execution_requirements = execution_requirements,
        **kwargs
    )

def _addon_request_path_ok(path, max_length):
    return (
        path and
        len(path) <= max_length and
        not path.startswith("-") and
        "@" not in path and
        ".." not in path and
        "\\" not in path and
        "\n" not in path and
        "\r" not in path and
        all([part not in ["", ".", ".."] for part in path.split("/")])
    )

def _swc_impl(ctx):
    swc_toolchain = ctx.toolchains["@aspect_rules_swc//swc:toolchain_type"]
    addon_tool = None
    addon_header = None
    addon_cohort = str(ctx.label)
    if addon_cohort.startswith("@@//"):
        addon_cohort = addon_cohort[2:]
    addon_root_dir = ctx.attr.root_dir if ctx.attr.root_dir not in ["", "."] else ""
    if ctx.attr.experimental_worker_tool:
        if (
            ctx.attr.output_dir or
            (ctx.attr.out_dir and not _addon_request_path_ok(ctx.attr.out_dir, 1024)) or
            (addon_root_dir and not _addon_request_path_ok(addon_root_dir, 1024)) or
            ctx.attr.source_maps not in ["false", "true"] or
            ctx.attr.default_ext != ".js" or
            ctx.attr.plugins or
            ctx.attr.args or
            ctx.attr.emit_isolated_dts or
            ctx.outputs.dts_outs or
            ctx.attr.source_root
        ):
            fail("experimental_worker_tool requires per-file JS or JS/map outputs, safe out_dir/root_dir, source_maps=false or true, default_ext=.js, and no source_root, plugins, args or declarations")
        if not ctx.files.srcs or not addon_cohort.startswith("//"):
            fail("experimental_worker_tool requires sources and a main-repository target")
        config = ctx.file.swcrc
        if not config or config.is_directory or not _addon_request_path_ok(config.path, 2039):
            fail("experimental_worker_tool requires a regular swcrc with a safe request path")
        addon_tool = ctx.attr.experimental_worker_tool[SwcWorkerToolInfo]
        if not _addon_request_path_ok(addon_tool.tree.path, 2039):
            fail("experimental_worker_tool requires a safe staged npm tree path")
        addon_header = ctx.actions.declare_file(ctx.label.name + ".worker.json")
        ctx.actions.write(addon_header, json.encode({
            "config": config.path,
            "cohort": addon_cohort,
            "npm_tree": addon_tool.tree.path,
            "root_dir": addon_root_dir,
        }))

    inputs = swc_toolchain.swcinfo.tool_files[:]

    args = ctx.actions.args()
    args.add("compile")

    # The root config file. Config options may be overridden by additional args.
    if ctx.attr.swcrc:
        args.add("--config-file", ctx.file.swcrc)
        inputs.append(ctx.file.swcrc)

    # Add user specified arguments *before* rule supplied arguments
    args.add_all(ctx.attr.args)

    args.add("--source-maps", ctx.attr.source_maps)
    if ctx.attr.source_maps != "false" and ctx.attr.source_root:
        args.add("--source-root", ctx.attr.source_root)

    plugin_cache = None
    plugins = [(p[DefaultInfo].files.to_list()[0], p[SwcPluginConfigInfo].config) for p in ctx.attr.plugins]

    if ctx.attr.plugins:
        plugin_cache = ctx.actions.declare_directory("{}_plugin_cache".format(ctx.label.name))

        null_file = "NUL" if platform_utils.host_platform_is_windows() else "/dev/null"

        # run swc once with a null input to compile the plugins into the plugin cache
        cache_args = ctx.actions.args()
        cache_args.add("compile")
        cache_io_args = ctx.actions.args()
        cache_io_args.add("--source-maps", "false")
        cache_io_args.add("--out-file", null_file)
        cache_io_args.add(null_file)
        _swc_action(
            ctx,
            swc_toolchain.swcinfo.swc_binary,
            arguments = [
                cache_args,
                _config_args(ctx, plugin_cache, plugins, emit_isolated_dts = False),
                cache_io_args,
            ],
            inputs = inputs + ctx.files.plugins,
            outputs = [plugin_cache],
            execution_requirements = {"supports-path-mapping": "1"},
        )

        inputs.append(plugin_cache)
        inputs.extend(ctx.files.plugins)

    config_args = _config_args(ctx, plugin_cache, plugins, ctx.attr.emit_isolated_dts)

    if ctx.attr.output_dir:
        if len(ctx.attr.srcs) != 1:
            fail("Under output_dir, there must be a single entry in srcs")
        if not ctx.files.srcs[0].is_directory:
            fail("Under output_dir, the srcs must be directories, not files")
        output_dir = ctx.actions.declare_directory(ctx.attr.out_dir if ctx.attr.out_dir else ctx.label.name)

        inputs.extend(ctx.files.srcs)

        output_sources = [output_dir]

        args.add_all(["--out-dir", output_dir], expand_directories = False)
        args.add_all([ctx.files.srcs[0]], expand_directories = False)

        _swc_action(
            ctx,
            swc_toolchain.swcinfo.swc_binary,
            inputs = inputs,
            arguments = [args, config_args],
            outputs = output_sources,
            execution_requirements = {"supports-path-mapping": "1"},
        )
    else:
        # Disable sandboxing for the SWC action by default since there is normally only
        # the source and config files as inputs and not complex dependency tree.
        #
        # This may be required for SWC issues with symlinks in the sandbox.
        # TODO: investigate removal of no-sandbox and adding of supports-path-mapping once SWC stops resolving
        # symlinks during transpilation, see https://github.com/swc-project/swc/pull/11585
        execution_requirements = {
            "no-sandbox": "1",
        }

        output_sources = []

        # Shared cache of package-relative directory prefixes, see _relative_to_package.
        dir_cache = {}

        # Declared js_outs may override the predicted output extensions, but only
        # when no default_ext is set: with a default_ext the output extension is
        # fully determined by the source extension. Leave None (feature inactive)
        # otherwise, to skip both the computation here and the matching in _to_outs.
        custom_js_outs = None
        if not ctx.attr.default_ext:
            custom_js_outs = [_relative_to_package(f, ctx, dir_cache) for f in ctx.outputs.js_outs]

        # Keep srcs in the same tree as a generated swcrc so its `jsc.baseUrl`/
        # `jsc.paths` cover them, see the copy_srcs_to_bin docs.
        copy_srcs_to_bin = ctx.attr.copy_srcs_to_bin and ctx.attr.swcrc and not ctx.file.swcrc.is_source

        source_file_dirname_cache = {}
        addon_output_names = {}

        # swc's default config parses .mts/.cts as plain ES since its first (ES)
        # entry only excludes .ts/.tsx, see
        # https://github.com/swc-project/swc/blob/v1.7.40/crates/swc/src/config/mod.rs#L855-L865
        # A user swcrc or --config-json governs the parser for all srcs and is
        # not overridden.
        user_config_json = [a for a in ctx.attr.args if a == "--config-json" or a.startswith("--config-json=")]
        typescript_config_args = None if ctx.attr.swcrc or user_config_json else _config_args(ctx, plugin_cache, plugins, ctx.attr.emit_isolated_dts, typescript_parser = True)

        for src in ctx.files.srcs:
            src_path = _relative_to_package(src, ctx, dir_cache)

            if addon_tool:
                prefix = ctx.label.package + "/" if ctx.label.package else ""
                root_prefix = addon_root_dir + "/" if addon_root_dir else ""
                if (
                    not src.is_source or
                    src.is_directory or
                    src.owner.package != ctx.label.package or
                    src.owner.workspace_name != ctx.label.workspace_name or
                    not src.path.startswith(prefix) or
                    not src_path.endswith((".ts", ".tsx")) or
                    (root_prefix and not src_path.startswith(root_prefix)) or
                    _is_typings_src(src_path) or
                    not _addon_request_path_ok(src.path, 2039)
                ):
                    fail("experimental_worker_tool requires package-local source .ts/.tsx files: %s" % src.path)
                src_path = src.path[len(prefix):]

            # This source file is a typings file and not transpiled
            if _is_typings_src(src_path):
                # Copy to the output directory if emitting dts files is enabled
                if ctx.attr.emit_isolated_dts:
                    output_sources.append(src)
                continue

            if _is_data_src(src_path):
                # Copy data to the output directory for behavior similar to tsc
                out_path = _to_out_path(src_path, ctx.attr.out_dir, ctx.attr.root_dir)
                out_file = ctx.actions.declare_file(out_path)
                copy_file_action(
                    ctx = ctx,
                    src = src,
                    dst = out_file,
                )
                output_sources.append(out_file)
                continue

            outs = _to_outs(ctx.attr.default_ext, src_path, ctx.attr.source_maps, ctx.attr.emit_isolated_dts, ctx.attr.allow_js, ctx.attr.out_dir, ctx.attr.root_dir, custom_js_outs)
            if not outs:
                # This source file is not a supported src
                continue
            js_out_path, map_out_path, dts_out_path = outs

            js_out = ctx.actions.declare_file(js_out_path)
            outputs = [js_out]

            if map_out_path:
                js_map_out = ctx.actions.declare_file(map_out_path)
                outputs.append(js_map_out)

            if dts_out_path:
                dts_out = ctx.actions.declare_file(dts_out_path)
                outputs.append(dts_out)

            if addon_tool:
                with_maps = ctx.attr.source_maps == "true"
                rooted_src = src_path[len(root_prefix):]

                # The CLI's overlapping-directory spelling is not a canonical map name.
                if ctx.attr.out_dir and (
                    (len(src_path.split("/")) > 1 and ctx.attr.out_dir.split("/")[0] == src_path.split("/")[0]) or
                    (len(rooted_src.split("/")) > 1 and ctx.attr.out_dir.split("/")[0] == rooted_src.split("/")[0])
                ):
                    fail("experimental_worker_tool cannot use an out_dir overlapping the source directory: %s" % src.path)
                output_prefix = ctx.attr.out_dir + "/" if ctx.attr.out_dir else ""
                request_dir = ctx.label.name + ".requests/"
                if (output_prefix + rooted_src.rsplit(".", 1)[0] + ".js").startswith(request_dir):
                    fail("experimental_worker_tool cannot place JS outputs inside generated request flags")
                if (
                    len(outputs) != (2 if with_maps else 1) or
                    not js_out.path.startswith("bazel-out/") or
                    not js_out.path.endswith("/bin/" + prefix + output_prefix + rooted_src.rsplit(".", 1)[0] + ".js") or
                    not _addon_request_path_ok(js_out.path, 2037)
                ):
                    fail("experimental_worker_tool cannot represent the JS output for %s" % src.path)
                output_key = js_out.path.lower()
                if output_key in addon_output_names:
                    fail("experimental_worker_tool output conflicts with %s on case-insensitive filesystems: %s" % (addon_output_names[output_key], src.path))
                addon_output_names[output_key] = src.path
                request_args = ["--src=" + src.path]
                if with_maps:
                    source_file_name = _calculate_source_file(ctx, src_path, source_file_dirname_cache)
                    root_depth = len(addon_root_dir.split("/")) if addon_root_dir else 0
                    out_depth = len(ctx.attr.out_dir.split("/")) if ctx.attr.out_dir else 0
                    expected_source = "../" * (len(src_path.split("/")) - 1 - root_depth + out_depth) + src_path if out_depth or root_depth else src_path.rsplit("/", 1)[-1]
                    if len(source_file_name) > 2048 - len("--source-file-name=") or source_file_name != expected_source:
                        fail("experimental_worker_tool cannot represent the JS/map request for %s" % src.path)
                    request_args.extend([
                        "--out-file=" + js_out.path,
                        "--source-maps=true",
                        "--source-file-name=" + source_file_name,
                    ])
                request = ctx.actions.declare_file(request_dir + src_path + ".flags")
                ctx.actions.write(request, "\n".join(request_args) + "\n")
                ctx.actions.run(
                    executable = addon_tool.node,
                    tools = [addon_tool.node, addon_tool.script, addon_tool.tree],
                    inputs = [src, ctx.file.swcrc, addon_header, request],
                    outputs = outputs,
                    arguments = [
                        "--preserve-symlinks-main",
                        addon_tool.script.path,
                        "--imports",
                        "--cohort=" + addon_cohort,
                        "--manifest=" + addon_header.path,
                        "--inline-output",
                        "--private-input-root=../../inputs",
                        "@" + request.path,
                    ],
                    env = {"BAZEL_BINDIR": "."},
                    mnemonic = "SWCWorkerCompile",
                    progress_message = "Compiling %{label} [swc %{input}]",
                    execution_requirements = {
                        "supports-workers": "1",
                        "supports-darwin-clone-private-worker-bootstrap": "1",
                        "requires-worker-protocol": "proto",
                        "no-remote": "1",
                        "requires-darwin-clone-executable": addon_tool.node.path,
                    } | ({"supports-darwin-clone-private-swc-addon-pair": "1"} if with_maps else {}) | ({"worker-key-mnemonic": "SWCWorkerCompileSmall"} if len(ctx.files.srcs) < 32 else {}),
                )
                output_sources.extend(outputs)
                continue

            src_input = copy_file_to_bin_action(ctx, src) if copy_srcs_to_bin else src

            src_args = ctx.actions.args()

            if ctx.attr.source_maps != "false":
                src_args.add("--source-file-name", _calculate_source_file(ctx, src_path, source_file_dirname_cache))

            src_args.add("--out-file", js_out)
            src_args.add(src_input)

            output_sources.extend(outputs)

            src_config_args = typescript_config_args if typescript_config_args != None and src_path.endswith((".mts", ".cts")) else config_args

            _swc_action(
                ctx,
                swc_toolchain.swcinfo.swc_binary,
                inputs = [src_input] + inputs,
                arguments = [
                    args,
                    src_config_args,
                    src_args,
                ],
                outputs = outputs,
                execution_requirements = execution_requirements,
            )

    output_sources_depset = depset(output_sources)

    transitive_sources = js_lib_helpers.gather_transitive_sources(
        sources = output_sources,
        targets = ctx.attr.srcs,
    )

    transitive_types = js_lib_helpers.gather_transitive_types(
        types = [],
        targets = ctx.attr.srcs,
    )

    npm_sources = js_lib_helpers.gather_npm_sources(
        srcs = ctx.attr.srcs,
        deps = [],
    )

    npm_package_store_infos = js_lib_helpers.gather_npm_package_store_infos(
        targets = ctx.attr.srcs + ctx.attr.data,
    )

    runfiles = js_lib_helpers.gather_runfiles(
        ctx = ctx,
        sources = transitive_sources,
        data = ctx.attr.data,
        deps = ctx.attr.srcs,
    )

    return [
        js_info(
            target = ctx.label,
            sources = output_sources_depset,
            types = depset(),  # swc does not emit types directly
            transitive_sources = transitive_sources,
            transitive_types = transitive_types,
            npm_sources = npm_sources,
            npm_package_store_infos = npm_package_store_infos,
        ),
        DefaultInfo(
            files = output_sources_depset,
            runfiles = runfiles,
        ),
    ]

swc = struct(
    implementation = _swc_impl,
    attrs = dict(_attrs, **_outputs),
    toolchains = ["@aspect_rules_swc//swc:toolchain_type"] + COPY_FILE_TO_BIN_TOOLCHAINS,
    calculate_outs = _calculate_outs,
)
