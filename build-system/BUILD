
alias(
    name = "ios_sim_arm64",
    actual = "@build_bazel_rules_apple//apple:ios_sim_arm64",
    visibility = ["//visibility:public"],
)

config_setting(
    name = "linux_arm64",
    constraint_values = [
        "@platforms//os:linux",
        "@platforms//cpu:aarch64",
    ],
)

config_setting(
    name = "linux_x86_64",
    constraint_values = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
)

exports_files([
    "GenerateStrings/GenerateStrings.py",
])
