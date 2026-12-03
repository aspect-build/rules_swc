"""Reject JS output names that alias on case-insensitive macOS volumes."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _collision_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "experimental_worker_tool output conflicts")
    return analysistest.end(env)

addon_collision_test = analysistest.make(_collision_impl, expect_failure = True)
