"""Analysis checks for source-map output name eligibility."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _cli_fallback_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "SWCCompile"]
    asserts.equals(env, 2, len(actions))
    for action in actions:
        asserts.true(env, "compile" in action.argv)
        asserts.false(env, "--clone-private-inline" in action.argv)
    return analysistest.end(env)

worker_map_name_cli_fallback_test = analysistest.make(_cli_fallback_impl)

def _source_root_fallback_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "SWCCompile"]
    asserts.equals(env, 1, len(actions))
    if actions:
        asserts.false(env, "--clone-private-inline" in actions[0].argv)
        asserts.true(env, "--source-root" in actions[0].argv)
    return analysistest.end(env)

worker_source_root_cli_fallback_test = analysistest.make(_source_root_fallback_impl)

def _directory_output_rejected_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "native_worker toolchain does not yet contain directory-output actions")
    return analysistest.end(env)

worker_directory_output_rejected_test = analysistest.make(
    _directory_output_rejected_impl,
    expect_failure = True,
)

def _map_free_worker_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "SWCCompile"]
    asserts.equals(env, 2, len(actions))
    for action in actions:
        asserts.true(env, "--clone-private-inline" in action.argv)
    return analysistest.end(env)

worker_map_name_map_free_test = analysistest.make(_map_free_worker_impl)

def _generated_rejected_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "experimental_generated_worker_srcs cannot safely compile")
    return analysistest.end(env)

worker_map_name_generated_rejected_test = analysistest.make(
    _generated_rejected_impl,
    expect_failure = True,
)
