"""Repository rules for fetching the swc toolchain.

For typical usage, see the snippets provided in the rules_swc release notes.

### Version matching

To keep the swc version in sync with non-Bazel tooling, use `swc_version_from`.

Currently this only works when a single, pinned version appears, see:
https://github.com/aspect-build/rules_ts/issues/308

For example, `package.json`:

```json
{
  "devDependencies": {
    "@swc/core": "1.3.37"
  }
}
```

Allows this in `WORKSPACE`:

```starlark
swc_register_toolchains(
    name = "swc",
    swc_version_from = "//:package.json",
)
```

"""

load("@bazel_skylib//lib:versions.bzl", "versions")
load("//swc/private:toolchains_repo.bzl", "PLATFORMS", "toolchains_repo")
load("//swc/private:versions.bzl", "TOOL_VERSIONS")

# Expose as Public API
# NB: we don't use the "most recent release" since swc has a history of often breaking Bazel usage
# with subtle changes that get through their tests.
# So instead, this reflects the latest version that is "known good" according to our test suite.
LATEST_SWC_VERSION = "v1.7.40"

# TODO(2.0): remove this alias
LATEST_VERSION = "v1.6.6"

_DOC = "Fetch external dependencies needed to run the SWC cli"
_ATTRS = {
    "swc_version": attr.string(doc = "Explicit version. If provided, the package.json is not read."),
    "swc_version_from": attr.label(doc = "Location of package.json which has a version for @swc/core."),
    "platform": attr.string(mandatory = True, values = PLATFORMS.keys()),
    "integrity_hashes": attr.string_dict(doc = "A mapping from platform to integrity hash."),
    "native_worker_sha256": attr.string_dict(doc = "Opt-in SHA-256 hashes for version-matched dual-mode macOS SWC binaries."),
}

# This package is versioned the same as the underlying rust binary we download
_NPM_PKG = "@swc/core"

_SWC_TOO_OLD = """

FATAL: swc version must be at least 1.3.25, as prior versions had bugs in the pure-rust CLI.

If you need swc version {}, then use rules_swc v0.20.2 or earlier.
Those releases of rules_swc call the NodeJS @swc/cli to access the Rust binding,
so they aren't affected by these bugs.

"""

# Read the swc version from package.json if requested
# buildifier: disable=function-docstring
def determine_version(rctx, swc_version, swc_version_from):
    if swc_version:
        return swc_version

    json_path = rctx.path(swc_version_from)
    p = json.decode(rctx.read(json_path))

    # Allow use of "resolved.json", see https://github.com/aspect-build/rules_js/pull/1221
    if "$schema" in p.keys() and p["$schema"] == "https://docs.aspect.build/rules/aspect_rules_js/docs/npm_translate_lock":
        # PNPM encodes peer dependencies in the version string that we need to strip out, e.g. "1.15.33(@swc/helpers@0.5.21)"
        v = p["version"].split("(")[0]
    elif "devDependencies" in p.keys() and _NPM_PKG in p["devDependencies"]:
        v = p["devDependencies"][_NPM_PKG]
    elif "dependencies" in p.keys() and _NPM_PKG in p["dependencies"]:
        v = p["dependencies"][_NPM_PKG]
    else:
        fail("key '{}' not found in either dependencies or devDependencies of {}".format(_NPM_PKG, json_path))
    if any([not seg.isdigit() for seg in v.split(".")]):
        fail("{} version in package.json must be exactly specified, not a semver range: {}.\n".format(_NPM_PKG, v) +
             "You can supply an exact 'swc_version' attribute to 'swc_register_toolchains' to bypass this check.")

    # package.json versions don't have a "v" prefix, but github distribution/tag does.
    return "v" + v

def _validate_native_worker_hashes(version, hashes):
    if not hashes:
        return
    parts = version[1:].split(".")
    if not version.startswith("v") or len(parts) != 3 or not all([part and part.isdigit() for part in parts]):
        fail("native_worker_sha256 requires an exact vMAJOR.MINOR.PATCH SWC release version")
    for platform, digest in hashes.items():
        if platform not in ["darwin-arm64", "darwin-x64"]:
            fail("native_worker_sha256 only supports darwin-arm64 and darwin-x64: %s" % platform)
        if len(digest) != 64 or not all([digest[i] in "0123456789abcdefABCDEF" for i in range(len(digest))]):
            fail("native_worker_sha256 requires a 64-digit hex SHA-256 for %s" % platform)

def _swc_repo_impl(repository_ctx):
    version = determine_version(repository_ctx, repository_ctx.attr.swc_version, repository_ctx.attr.swc_version_from)
    worker_hashes = repository_ctx.attr.native_worker_sha256
    _validate_native_worker_hashes(version, worker_hashes)
    if not versions.is_at_least("1.3.25", version.lstrip("v")):
        fail(_SWC_TOO_OLD.format(version))
    platform = repository_ctx.attr.platform
    worker_digest = worker_hashes.get(platform)
    filename = ("swcx-worker-" if worker_digest else "swc-") + platform

    # The binaries of the SWC cli releases for windows are suffixed with ".exe"
    if platform.startswith("win32"):
        filename += ".exe"

    url = "https://github.com/swc-project/swc/releases/download/{0}/{1}".format(
        version,
        filename,
    )

    integrity = repository_ctx.attr.integrity_hashes.get(
        platform,
        None,
    )
    if not worker_digest and not integrity:
        if version not in TOOL_VERSIONS.keys():
            fail("""\
swc version {} does not have hashes mirrored in aspect_rules_swc, please either
    - Set the integrity_hashes attribute to a dictionary of platform/hash
    - Choose one of the mirrored versions: {}
""".format(version, TOOL_VERSIONS.keys()))

        integrity = TOOL_VERSIONS[version][platform]

    if worker_digest:
        # One verified artifact supplies both the CLI and worker entry points.
        repository_ctx.download(output = "swcx-worker", url = url, sha256 = worker_digest, executable = True)
        filename = "swcx-worker"
    else:
        repository_ctx.download(output = filename, url = url, integrity = integrity, executable = True)
    worker_attr = '    native_worker = "swcx-worker",\n' if worker_digest else ""
    build_content = """#Generated by swc/repositories.bzl
load("@aspect_rules_swc//swc:toolchain.bzl", "swc_toolchain")
swc_toolchain(
    name = "swc_toolchain",
    target_tool = "%s",
%s)
""" % (filename, worker_attr)

    # Base BUILD file for this repository
    repository_ctx.file("BUILD.bazel", build_content)

    # Bazel <8.3.0 lacks repository_ctx.repo_metadata
    if not hasattr(repository_ctx, "repo_metadata"):
        return None

    return repository_ctx.repo_metadata(reproducible = True)

swc_repositories = repository_rule(
    _swc_repo_impl,
    doc = _DOC,
    attrs = _ATTRS,
)

# Wrapper macro around everything above, this is the primary API
def swc_register_toolchains(name, swc_version = None, swc_version_from = None, platforms = PLATFORMS.keys(), register = True, **kwargs):
    """Convenience macro for users which does typical setup.

    - create a repository for each built-in platform like "swc_linux_amd64"
    - create a repository exposing toolchains for each platform like "swc_platforms"
    - register a toolchain pointing at each platform
    Users can avoid this macro and do these steps themselves, if they want more control.

    Args:
        name: base name for all created repos; we recommend `swc`
        swc_version_from: label of a json file which declares an `@swc/core` version.

            This may be a `package.json` file, with "@swc/core" in the dependencies or
            devDependencies property, and the version exactly specified.

            With rules_js v1.32.0 or greater, it may also be a `resolved.json` file
            produced by `npm_translate_lock`, such as
            `@npm//path/to/linked:@swc/core/resolved.json`

            Exactly one of `swc_version` or `swc_version_from` must be set.
        swc_version: version of the swc project, from https://github.com/swc-project/swc/releases
            Exactly one of `swc_version` or `swc_version_from` must be set.
        platforms: list of platforms (must be a key in PLATFORMS) to register toolchains for.
            Defaults to all platforms.
        register: whether to call through to native.register_toolchains.
            Should be True for WORKSPACE users, but false when used under bzlmod extension
        native_worker_sha256: optional platform-to-SHA-256 map for the exact-version
            swcx-worker-darwin-arm64/x64 release binary used for both CLI and worker.
        **kwargs: passed to each swc_repositories call
    """

    if (swc_version and swc_version_from) or (not swc_version_from and not swc_version):
        fail("Exactly one of 'swc_version' or 'swc_version_from' must be set.")

    for platform in kwargs.get("native_worker_sha256", {}):
        if platform not in platforms:
            fail("native_worker_sha256 platform %s is not registered in platforms" % platform)

    for platform in platforms:
        swc_repositories(
            name = name + "_" + platform,
            platform = platform,
            swc_version = swc_version,
            swc_version_from = swc_version_from,
            **kwargs
        )
        if register:
            native.register_toolchains("@%s_toolchains//:%s_toolchain" % (name, platform))

    toolchains_repo(
        name = name + "_toolchains",
        user_repository_name = name,
        platforms = platforms,
    )
