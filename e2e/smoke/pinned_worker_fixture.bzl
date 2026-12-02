"""Optional checksum-pinned local worker toolchain for manual smoke tests."""

def _fixture_repo_impl(ctx):
    path = ctx.os.environ.get("SWC_WORKER_FIXTURE_PATH", "")
    digest = ctx.os.environ.get("SWC_WORKER_FIXTURE_SHA256", "")
    if not path.startswith("/") or len(digest) != 64 or not all([digest[i] in "0123456789abcdefABCDEF" for i in range(len(digest))]):
        fail("set SWC_WORKER_FIXTURE_PATH to an absolute dual-mode binary and SWC_WORKER_FIXTURE_SHA256 to its checksum")
    ctx.download(url = "file://" + path, output = "swcx-worker", sha256 = digest, executable = True)
    ctx.file("BUILD.bazel", """load("@aspect_rules_swc//swc:toolchain.bzl", "swc_toolchain")
swc_toolchain(
    name = "compiler",
    target_tool = "swcx-worker",
    native_worker = "swcx-worker",
)
toolchain(
    name = "fixture_toolchain",
    toolchain = ":compiler",
    toolchain_type = "@aspect_rules_swc//swc:toolchain_type",
    exec_compatible_with = ["@platforms//os:macos", "@platforms//cpu:aarch64"],
)
""")

_fixture_repo = repository_rule(
    implementation = _fixture_repo_impl,
    environ = ["SWC_WORKER_FIXTURE_PATH", "SWC_WORKER_FIXTURE_SHA256"],
)

def _fixture_impl(ctx):
    _fixture_repo(name = "pinned_worker_fixture")

fixture = module_extension(implementation = _fixture_impl)
