const std = @import("std");
const builtin = @import("builtin");

comptime {
    if (!std.mem.eql(u8, builtin.zig_version_string, std.mem.trim(u8, @embedFile(".zigversion"), "\r\n")))
        @compileError("z_llvm requires Zig 0.17.0; invoke that compiler explicitly (see README.md)");
}

pub fn build(b: *std.Build) void {
    // Nested tool invocations inherit the same project compiler. The patched
    // emitter remains independently selected through ZIG_EMITTER/ZIG_SOURCE_DIR.
    b.graph.environ_map.put("PATH", b.fmt("{s}:{s}", .{
        std.fs.path.dirname(b.graph.zig_exe) orelse ".",
        b.graph.environ_map.get("PATH") orelse "/usr/bin:/bin",
    })) catch @panic("out of memory");
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const regex_probe = b.addExecutable(.{ .name = "tool-regex-probe", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/tool_regex_probe.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    const regex_options = b.addOptions();
    regex_options.addOptionPath("probe", regex_probe.getEmittedBin());
    const regex_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/tool_regex_test.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    regex_tests.root_module.addOptions("test_options", regex_options);
    const run_regex_tests = b.addRunArtifact(regex_tests);
    run_regex_tests.has_side_effects = true;
    const verify_regex = b.addSystemCommand(&.{ "sha256sum", "--check", "tools/vendor/regex.SHA256SUMS" });
    verify_regex.setCwd(b.path("."));
    run_regex_tests.step.dependOn(&verify_regex.step);
    b.step("verify-regex-source", "Verify the pinned public regex source snapshot").dependOn(&verify_regex.step);
    b.step("test-tool-regex", "Check production regex assertions through owned child processes").dependOn(&run_regex_tests.step);

    const verify_audit = b.addSystemCommand(&.{ "sha256sum", "--check", "--quiet", "tools/vendor/source_audit.SHA256SUMS" });
    verify_audit.setCwd(b.path("."));
    b.step("verify-source-audit", "Verify the pinned shared source-audit snapshot").dependOn(&verify_audit.step);
    const source_audit = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/vendor/source_audit/src/main.zig", "--", "--include", "src" });
    source_audit.setCwd(b.path("."));
    source_audit.addPassthruArgs();
    source_audit.step.dependOn(&verify_audit.step);
    b.step("source-audit", "Report source metrics and imports with optional consumer rule JSON").dependOn(&source_audit.step);

    const exe = b.addExecutable(.{
        .name = "z_llvm",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = b.option(bool, "strip", "Strip compiler debug information"),
            .omit_frame_pointer = b.option(bool, "omit-frame-pointer", "Omit compiler frame pointers"),
        }),
    });
    if (b.option(std.Build.LazyPath, "zllvm-object-provider", "Use this z_llvm executable to emit the z_llvm compiler object")) |provider| {
        if (@hasDecl(std.Build.Step.Compile, "setZllvmObjectProvider")) {
            exe.setZllvmObjectProvider(provider);
        } else {
            exe.step.dependOn(&b.addFail("-Dzllvm-object-provider requires a Zig build runner with object-provider support").step);
        }
    }
    b.installArtifact(exe);

    const profile_probe = b.addExecutable(.{ .name = "profile-events-probe", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/profile_events_probe.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    profile_probe.root_module.addImport("profile", b.createModule(.{
        .root_source_file = b.path("src/compilation_profile.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }));
    const profile_options = b.addOptions();
    profile_options.addOptionPath("compiler", exe.getEmittedBin());
    profile_options.addOptionPath("probe", profile_probe.getEmittedBin());
    const profile_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/profile_events_test.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }), .filters = &.{ "profiling preserves", "owned process timeout retains" } });
    profile_tests.root_module.addOptions("test_options", profile_options);
    const profile_run = b.addRunArtifact(profile_tests);
    profile_run.has_side_effects = true;
    b.step("test-profile-events", "Check profiling output and interrupted owned processes").dependOn(&profile_run.step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the z_llvm tool");
    run_step.dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{
        .filters = b.option([]const []const u8, "test-filter", "Run matching unit tests") orelse &.{},
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const test_step = b.step("test", "Run unit tests and the compiler-rt ABI differential gate");
    const unit_run = b.addRunArtifact(unit_tests);
    test_step.dependOn(&unit_run.step);
    const test_unit_step = b.step("test-unit", "Run isolated compiler unit tests without external integration tools");
    test_unit_step.dependOn(&unit_run.step);

    const compilation_contract = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/run_compilation_contract.zig", "--" });
    compilation_contract.addPassthruArgs();
    compilation_contract.step.dependOn(b.getInstallStep());
    b.step("compilation-contract", "Check explicit optimization across IR, AIR, object, assembly and owner routes").dependOn(&compilation_contract.step);
    const breadth_controls = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "--dep", "validation", "-Mroot=src/distribution_execution_breadth_gate.zig", "-Mvalidation=tools/cohort_validation_support.zig", "--" });
    breadth_controls.addPassthruArgs();
    b.step("execution-breadth-controls", "Execute authenticated compiler-core additions and negative controls").dependOn(&breadth_controls.step);

    const abi_diff_run = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/run_abi_differential.zig", "--" });
    abi_diff_run.setCwd(b.path("."));
    abi_diff_run.addPassthruArgs();
    abi_diff_run.step.dependOn(b.getInstallStep());
    const abi_diff_step = b.step("abi-differential", "Run mandatory audited compiler-rt ABI differential gate");
    abi_diff_step.dependOn(&abi_diff_run.step);
    test_step.dependOn(&abi_diff_run.step);

    const structural_smoke_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/structural_smoke.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const structural_smoke_step = b.step("structural-smoke", "Compile structural facade smoke tests");
    structural_smoke_step.dependOn(&b.addRunArtifact(structural_smoke_tests).step);

    const release_pipeline_policy_report = b.addExecutable(.{
        .name = "release_pipeline_policy_report",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/report_release_pipeline_policy.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const release_pipeline_policy_step = b.step("release-pipeline-policy", "Report release pipeline pass implementation and placeholder policy");
    release_pipeline_policy_step.dependOn(&b.addRunArtifact(release_pipeline_policy_report).step);

    addToolStepWithArgs(b, "compare-opt", "Run optimizer fixture comparison; pass optional fixture args after --", "tools/compare_opt.zig");
    addToolStep(b, "optimizer-correctness", "Execute optimizer regressions against LLVM 22", "tools/run_optimizer_correctness.zig");
    addToolStepWithFixedArgs(b, "compare-codegen-asm", "Compare generated x86_64 assembly fixtures", "tools/compare_codegen.zig", &.{"--mode=asm"});
    addToolStepWithFixedArgs(b, "compare-codegen-objdump", "Compare generated x86_64 object disassembly fixtures", "tools/compare_codegen.zig", &.{"--mode=objdump"});
    addToolStepWithFixedArgs(b, "compare-codegen-readelf", "Compare generated x86_64 object symbol and relocation fixtures", "tools/compare_codegen.zig", &.{"--mode=readelf"});
    addToolStepWithArgs(b, "lint-zig-ir-manifest", "Lint the Zig IR fixture manifest; pass optional args after --", "tools/lint_zig_ir_manifest.zig");
    addToolStepWithArgs(b, "zig-corpus", "Run accepted Zig IR corpus rows; pass optional manifest after --", "tools/run_zig_corpus.zig");
    addToolStep(b, "generated-scalar-diff", "Run generated scalar differential checks", "tools/run_generated_scalar_diff.zig");
    addToolStep(b, "memset-diff", "Execute retained memset family and compositions against LLVM", "tools/run_memset_diff.zig");
    addToolStep(b, "byte-loops-diff", "Execute checked strncpy and scalar byte loops against LLVM", "tools/run_byte_loops_diff.zig");
    addToolStep(b, "memcpy-diff", "Execute retained checked memcpy and compositions against LLVM", "tools/run_memcpy_diff.zig");
    addToolStepWithArgs(b, "behavioral-diff", "Execute composed programs against an independent LLVM reference", "tools/run_behavioral_diff.zig");
    const internal = b.step("test-internal", "Run independent x86-64 optimizer, floating-point, behavioral, generated and native checks");
    const internal_units = b.step("test-internal-unit", "Check the independent models, interpreter and validation controls");
    internal.dependOn(internal_units);
    internal_units.dependOn(&b.addSystemCommand(&.{ b.graph.zig_exe, "test", "tools/internal_nightly.zig" }).step);
    for ([_]struct { name: []const u8, source: []const u8, description: []const u8 }{
        .{ .name = "test-optimizer-internal", .source = "tools/internal_optimizer.zig", .description = "Interpret integer optimizer regressions and localize pass failures" },
        .{ .name = "test-optimizer-native", .source = "tools/internal_optimizer_native.zig", .description = "Execute the full integer fixture (--audit --integer-log PATH --floating-log PATH for LLVM 22)" },
        .{ .name = "test-optimizer-fixtures", .source = "tools/internal_optimizer_fixtures.zig", .description = "Check eight optimizer fixtures with GCC harnesses (--audit --independent-log PATH for LLVM 22)" },
        .{ .name = "test-floating-internal", .source = "tools/internal_floating.zig", .description = "Check floating-point objects with GCC drivers and independent answers (--case ID)" },
        .{ .name = "test-behavioral-internal", .source = "tools/run_behavioral_internal.zig", .description = "Compare direct and optimized objects with independent models (--case ID, --audit for Clang 22)" },
        .{ .name = "test-generated-internal", .source = "tools/internal_generated.zig", .description = "Generate, execute and reduce deterministic integer programs (--seed N --count N --report PATH)" },
        .{ .name = "test-native-internal", .source = "tools/internal_native.zig", .description = "Run independent memory and SysV ABI checks with native Zig and GCC (--case ID, --mode MODE)" },
    }) |suite| {
        const tests = b.addSystemCommand(&.{ b.graph.zig_exe, "test", suite.source });
        internal_units.dependOn(&tests.step);
        const run_suite = b.addSystemCommand(&.{"env"});
        if (b.graph.environ_map.get("ZLLVM_EXE") == null) {
            run_suite.addFileArg2(exe.getEmittedBin(), .{ .prefix = "ZLLVM_EXE=", .make_absolute = true });
        }
        run_suite.addArgs(&.{ b.graph.zig_exe, "run", suite.source, "--" });
        run_suite.addPassthruArgs();
        b.step(suite.name, suite.description).dependOn(&run_suite.step);
        internal.dependOn(&run_suite.step);
    }
    const real_program_run = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/run_real_program.zig", "--" });
    real_program_run.step.dependOn(b.getInstallStep());
    real_program_run.addPassthruArgs();
    b.step("real-program", "Compare an unchanged pinned upstream Zig program with local optimizer and codegen").dependOn(&real_program_run.step);
    const fibonacci_run = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/run_real_program.zig", "--", "--manifest=test/real_programs/recursive_fibonacci.json", "--codegen-reachable" });
    fibonacci_run.step.dependOn(b.getInstallStep());
    fibonacci_run.addPassthruArgs();
    b.step("fibonacci-regression", "Execute the unchanged pinned Fibonacci program in Fast, Safe and Small").dependOn(&fibonacci_run.step);
    const upstream_c_run = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/run_upstream_c_program.zig", "--" });
    upstream_c_run.step.dependOn(b.getInstallStep());
    upstream_c_run.addPassthruArgs();
    b.step("upstream-c-program", "Compare the unchanged upstream C fixture and integer-varargs native canary").dependOn(&upstream_c_run.step);
    const input_program = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/run_input_program.zig", "--" });
    input_program.step.dependOn(b.getInstallStep());
    input_program.addPassthruArgs();
    b.step("input-program", "Execute the frozen input corpus against unchanged upstream JSON-dump").dependOn(&input_program.step);
    const zig_input_program = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/run_real_program.zig", "--", "--manifest=test/real_programs/migrate_langref.json", "--codegen-reachable", "--replay-owners" });
    zig_input_program.step.dependOn(b.getInstallStep());
    zig_input_program.addPassthruArgs();
    b.step("zig-input-program", "Execute the file corpus against Zig's unchanged language-reference migration tool").dependOn(&zig_input_program.step);
    const docs_tool = "tools/check_project_docs.zig";
    const docs_check = b.addSystemCommand(&.{ b.graph.zig_exe, "run", docs_tool, "--" });
    docs_check.addPassthruArgs();
    const docs_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "test", docs_tool });
    docs_check.step.dependOn(&docs_tests.step);
    b.step("check-docs", "Validate documentation files, headings and accepted status").dependOn(&docs_check.step);
    addToolStep(b, "check-zig-stage4-emitter", "Check the authoritative Zig stage4 emitter", "tools/check_zig_stage4_emitter.zig");
    addToolStep(b, "focused-codegen-canaries", "Run procedural fma and __multi3 codegen canaries (non-gating)", "tools/run_focused_codegen_canaries.zig");
    addToolStepWithArgs(b, "real-candidates-v2", "Build the mode-stable real-row candidate denominator", "tools/build_real_candidates_v2.zig");
    const candidates_v3_run = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/build_real_candidates_v3.zig", "--" });
    candidates_v3_run.addPassthruArgs();
    b.step("real-candidates-v3", "Derive the audited current-pin candidate population").dependOn(&candidates_v3_run.step);
    addToolStepWithArgs(b, "freeze-real-candidate-facts", "Freeze and verify semantic candidate facts without deleting raw inputs", "tools/freeze_real_candidate_facts.zig");
    addToolStepWithArgs(b, "fixed-program-baseline", "Measure the frozen non-gating workload matrix", "tools/fixed_program_baseline.zig");
    addToolStepWithArgs(b, "run-checked", "Capture a command with durable logs and disk telemetry", "tools/run_checked.zig");
    addToolStepWithArgs(b, "validation-progress", "Read a validation command's durable progress", "tools/validation_progress.zig");
    addToolStepWithArgs(b, "validation-snapshot", "Freeze or verify source membership and hashes", "tools/validation_snapshot.zig");
    addToolStepWithArgs(b, "validation-compiler", "Prepare one compiler mode in a separate prefix with a build receipt", "tools/build_validation_compiler.zig");
    const global_probe_module = b.createModule(.{ .root_source_file = b.path("src/global_data_probe.zig"), .target = b.graph.host, .optimize = optimize });
    const global_probe_exe = b.addExecutable(.{ .name = "inspect-global-data", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/inspect_global_data.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "global_probe", .module = global_probe_module }},
    }) });
    const global_probe_run = b.addRunArtifact(global_probe_exe);
    global_probe_run.addPassthruArgs();
    b.step(
        "inspect-global-data",
        "Inspect global decoder failures without function selection",
    ).dependOn(&global_probe_run.step);
    const process_module = b.createModule(.{ .root_source_file = b.path("tools/vendor/process/src/root.zig"), .target = b.graph.host, .optimize = optimize });
    const process_fixture = b.addExecutable(.{ .name = "validation-process-fixture", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/vendor/process/tests/fixture.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "process", .module = process_module }},
    }) });
    const validation_options = b.addOptions();
    validation_options.addOptionPath("fixture", process_fixture.getEmittedBin());
    const checked_probe = b.addExecutable(.{ .name = "validation-checked-probe", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/run_checked.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    validation_options.addOptionPath("checked_runner", checked_probe.getEmittedBin());
    const log_fixture = b.addExecutable(.{ .name = "validation-log-fixture", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/validation/log_fixture.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    validation_options.addOptionPath("log_fixture", log_fixture.getEmittedBin());
    validation_options.addOption([]const u8, "workspace_root", std.Io.Dir.cwd().realPathFileAlloc(b.graph.io, ".", b.allocator) catch @panic("workspace path unavailable"));
    const real_policy_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/validation_tests.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    real_policy_tests.root_module.addOptions("test_options", validation_options);
    const policy_run = b.addRunArtifact(real_policy_tests);
    policy_run.has_side_effects = true;
    const verify_validation = b.addSystemCommand(&.{ "sha256sum", "--check", "--quiet", "tools/vendor/process.SHA256SUMS", "tools/vendor/test_support.SHA256SUMS" });
    const verify_query = b.addSystemCommand(&.{ "sha256sum", "--check", "--quiet", "tools/vendor/query.SHA256SUMS", "tools/vendor/query_regex.SHA256SUMS" });
    verify_query.setCwd(b.path("."));
    b.step("verify-query-source", "Verify the validation query library and its private regex source").dependOn(&verify_query.step);
    verify_validation.setCwd(b.path("."));
    policy_run.step.dependOn(&verify_validation.step);
    b.step("verify-validation-sources", "Verify pinned process and test-support provider sources").dependOn(&verify_validation.step);
    b.step("real-program-policy-tests", "Check process lifecycle, candidate admission and object provenance controls").dependOn(&policy_run.step);
    const derive_real_candidate_definition_run = b.addSystemCommand(&.{
        b.graph.zig_exe,
        "run",
        "tools/derive_real_candidate_definition.zig",
        "--",
    });
    derive_real_candidate_definition_run.addPassthruArgs();
    const derive_real_candidate_definition_step = b.step(
        "derive-real-candidate-definition",
        "Derive the pinned rank-2 definition mapping sidecar",
    );
    derive_real_candidate_definition_step.dependOn(&derive_real_candidate_definition_run.step);
    const real_candidate_definition_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/derive_real_candidate_definition.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const real_candidate_definition_test_step = b.step(
        "test-real-candidate-definition-mapper",
        "Run the pure-Zig rank-2 definition mapper tests",
    );
    real_candidate_definition_test_step.dependOn(&b.addRunArtifact(real_candidate_definition_tests).step);
    const inbox206_cn_acceptance_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zllvm_inbox206/cn_acceptance.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const inbox206_cn_acceptance_test_step = b.step(
        "test-inbox206-cn-acceptance-runner",
        "Run the private combined CN acceptance-runner synthetic tests",
    );
    inbox206_cn_acceptance_test_step.dependOn(&b.addRunArtifact(inbox206_cn_acceptance_tests).step);
    const inbox206_cn_acceptance = b.addExecutable(.{
        .name = "zllvm-inbox206-cn-acceptance",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zllvm_inbox206/cn_acceptance.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const inbox206_cn_acceptance_step = b.step(
        "inbox206-cn-acceptance",
        "Run the non-default combined CN acceptance runner",
    );
    const inbox206_cn_acceptance_run = b.addRunArtifact(inbox206_cn_acceptance);
    inbox206_cn_acceptance_run.addPassthruArgs();
    inbox206_cn_acceptance_step.dependOn(&inbox206_cn_acceptance_run.step);
    const inbox206_cn_acceptance_check_step = b.step(
        "check-inbox206-cn-acceptance-runner",
        "Compile the combined CN acceptance runner without executing it",
    );
    inbox206_cn_acceptance_check_step.dependOn(&inbox206_cn_acceptance.step);
    addToolStep(b, "readiness", "Run the full readiness gate", "tools/run_readiness_checks.zig");
    addToolStep(b, "handoff", "Run optimizer/codegen handoff validation", "tools/run_handoff_validation.zig");
    addToolStepWithArgs(b, "distribution-object", "Run selected ReleaseFast object gate", "tools/run_distribution_object_m1.zig");
    addToolStep(b, "distribution-executable", "Run selected ReleaseFast executable gate", "tools/run_distribution_executable_m1.zig");
    addToolStep(b, "distribution-releasesafe-object", "Run selected ReleaseSafe object and executable ABI gate", "tools/run_distribution_releasesafe_object_m2.zig");
    addToolStep(b, "distribution-releasesmall-object", "Run selected ReleaseSmall object gate", "tools/run_distribution_releasesmall_object_m3.zig");
    addToolStep(b, "distribution-releasesmall-executable", "Run selected ReleaseSmall executable gate", "tools/run_distribution_releasesmall_executable_m3.zig");
    addToolStep(b, "distribution-releasesmall-boundary", "Run selected ReleaseSmall boundary exclusions", "tools/run_distribution_releasesmall_boundary_m3.zig");
    addToolStep(b, "distribution-debug-object", "Run selected Debug object gate", "tools/run_distribution_debug_object_m4.zig");
    addToolStep(b, "distribution-debug-executable", "Run selected Debug executable gate", "tools/run_distribution_debug_executable_m4.zig");
    addToolStep(b, "distribution-debug-unwind", "Run selected Debug unwind/DWARF boundary gate", "tools/run_distribution_debug_unwind_boundary.zig");
    addToolStep(b, "distribution-linker-boundary", "Run linker/CRT ownership boundary gate", "tools/run_distribution_linker_boundary.zig");
    addToolStep(b, "distribution-aarch64-boundary", "Run AArch64 object target boundary gate", "tools/run_distribution_aarch64_object_boundary.zig");
    addToolStepWithArgs(b, "distribution-all", "Run selected distribution gates, native-link proof/probe, and boundary gates", "tools/run_distribution_all_gates.zig");
    addToolStepWithArgs(b, "distribution-real-rows", "Run ranked real compiler-core rows through staged replacement gate", "tools/run_distribution_real_rows.zig");
    const execution_oracle_v1 = b.addExecutable(.{
        .name = "execution-oracle-v1",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/execution_oracle_v1.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const execution_oracle_v1_run = b.addRunArtifact(execution_oracle_v1);
    execution_oracle_v1_run.addPassthruArgs();
    const execution_oracle_v1_step = b.step(
        "execution-oracle-v1",
        "Run the non-default current-pin one-row execution oracle",
    );
    execution_oracle_v1_step.dependOn(&execution_oracle_v1_run.step);
    const execution_oracle_v1_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/execution_oracle_v1.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const execution_oracle_v1_test_step = b.step(
        "test-execution-oracle-v1",
        "Run focused synthetic execution-oracle-v1 tests",
    );
    execution_oracle_v1_test_step.dependOn(&b.addRunArtifact(execution_oracle_v1_tests).step);
    const artifact_store_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zllvm_artifact_store.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const artifact_store_test_step = b.step(
        "artifact-store-test",
        "Run isolated artifact-store integrity tests",
    );
    artifact_store_test_step.dependOn(&b.addRunArtifact(artifact_store_tests).step);
    addToolStepWithArgs(b, "artifact-store", "Publish, verify, retrieve, or collect artifacts", "tools/zllvm_artifact_store.zig");
    const verify_file_audit = b.addSystemCommand(&.{ "sha256sum", "--check", "--quiet", "tools/vendor/file_audit.SHA256SUMS", "tools/vendor/process.SHA256SUMS", "tools/vendor/test_support.SHA256SUMS" });
    verify_file_audit.setCwd(b.path("."));
    b.step("verify-file-audit-source", "Verify the unchanged filesystem audit provider").dependOn(&verify_file_audit.step);
    const storage_cleanup = b.addExecutable(.{ .name = "clean-storage", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/clean_storage.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    storage_cleanup.step.dependOn(&verify_file_audit.step);
    const storage_cleanup_run = b.addRunArtifact(storage_cleanup);
    storage_cleanup_run.addPassthruArgs();
    storage_cleanup_run.has_side_effects = true;
    b.step("storage-cleanup", "Review storage; pass -- --apply for guarded collection").dependOn(&storage_cleanup_run.step);
    const storage_cleanup_tests = b.addTest(.{ .filters = &.{"storage cleanup:"}, .root_module = b.createModule(.{
        .root_source_file = b.path("tools/clean_storage.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    storage_cleanup_tests.step.dependOn(&verify_file_audit.step);
    const storage_cleanup_test_run = b.addRunArtifact(storage_cleanup_tests);
    if (b.graph.environ_map.get("ZLLVM_TEMP_ROOT")) |dir| storage_cleanup_test_run.setCwd(.{ .cwd_relative = dir });
    storage_cleanup_test_run.has_side_effects = true;
    const storage_cleanup_cli_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/storage_product_cli_tests.zig", "--", "collection" });
    storage_cleanup_cli_tests.addArtifactArg(storage_cleanup);
    const storage_cleanup_test_step = b.step("test-storage-cleanup", "Run isolated storage retention, mutation and CLI checks");
    storage_cleanup_test_step.dependOn(&storage_cleanup_test_run.step);
    storage_cleanup_test_step.dependOn(&storage_cleanup_cli_tests.step);
    const storage_generated_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/storage_product_cli_tests.zig", "--", "generated" });
    storage_generated_tests.addArtifactArg(storage_cleanup);
    storage_cleanup_test_step.dependOn(&storage_generated_tests.step);
    const command_cache_cli_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/storage_product_cli_tests.zig", "--", "command_cache" });
    command_cache_cli_tests.addArtifactArg(storage_cleanup);
    storage_cleanup_test_step.dependOn(&command_cache_cli_tests.step);
    const reviewed_products_cli_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/storage_product_cli_tests.zig", "--", "reviewed" });
    reviewed_products_cli_tests.addArtifactArg(storage_cleanup);
    storage_cleanup_test_step.dependOn(&reviewed_products_cli_tests.step);
    const storage_checked_runner = b.addExecutable(.{ .name = "storage-checked-runner", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/run_checked.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    const storage_lifecycle_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/storage_lifecycle_cli_tests.zig", "--" });
    storage_lifecycle_tests.addArtifactArg(storage_cleanup);
    storage_lifecycle_tests.addArtifactArg(storage_checked_runner);
    storage_cleanup_test_step.dependOn(&storage_lifecycle_tests.step);
    const storage_workspace_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/storage_workspace_cli_tests.zig", "--" });
    storage_workspace_tests.addArtifactArg(storage_cleanup);
    storage_workspace_tests.addArtifactArg(storage_checked_runner);
    storage_workspace_tests.addPassthruArgs();
    b.step("test-storage-workspace", "Exercise managed workspace retention and release through the CLI").dependOn(&storage_workspace_tests.step);
    storage_cleanup_test_step.dependOn(&storage_workspace_tests.step);
    const storage_worktree_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/storage_worktree_cli_tests.zig", "--" });
    storage_worktree_tests.addArtifactArg(storage_cleanup);
    storage_worktree_tests.addArtifactArg(storage_checked_runner);
    storage_cleanup_test_step.dependOn(&storage_worktree_tests.step);
    const storage_behavior_runner = b.addExecutable(.{ .name = "storage-behavior-runner", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/run_upstream_behavior.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    const storage_behavior_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "run", "tools/storage_behavior_cli_tests.zig", "--" });
    storage_behavior_tests.addArtifactArg(storage_cleanup);
    storage_behavior_tests.addArtifactArg(storage_behavior_runner);
    const captured_object_auditor = b.addExecutable(.{ .name = "audit-captured-object", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/audit_captured_object.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    storage_behavior_tests.addArtifactArg(captured_object_auditor);
    storage_behavior_tests.addArtifactArg(exe);
    const captured_object_tests = b.addTest(.{ .filters = &.{"object audit"}, .root_module = b.createModule(.{
        .root_source_file = b.path("tools/audit_captured_object.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    storage_behavior_tests.step.dependOn(&b.addRunArtifact(captured_object_tests).step);
    storage_cleanup_test_step.dependOn(&storage_behavior_tests.step);
    b.step("test-behavior-storage", "Check behavior capture storage and independent object audits").dependOn(&storage_behavior_tests.step);
    const preopt_tests = b.addTest(.{ .filters = &.{ "preopt", "upstream outcomes" }, .root_module = b.createModule(.{
        .root_source_file = b.path("tools/run_upstream_behavior.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    const preopt_step = b.step("test-preopt-behavior", "Check separate local optimization/object captures and behavior bindings");
    preopt_step.dependOn(&b.addRunArtifact(preopt_tests).step);
    preopt_step.dependOn(&storage_behavior_tests.step);
    const event_audit = b.addExecutable(.{ .name = "audit-native-events", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/audit_native_events.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseFast,
    }) });
    event_audit.step.dependOn(&verify_file_audit.step);
    const event_audit_run = b.addRunArtifact(event_audit);
    event_audit_run.addPassthruArgs();
    event_audit_run.has_side_effects = true;
    b.step("audit-native-events", "Audit complete live native-event streams without deleting them").dependOn(&event_audit_run.step);
    const event_audit_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/audit_native_events.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    event_audit_tests.step.dependOn(&verify_file_audit.step);
    const event_audit_test_run = b.addRunArtifact(event_audit_tests);
    event_audit_test_run.has_side_effects = true;
    b.step("test-native-event-audit", "Check event-stream semantics, report bindings and changed inputs").dependOn(&event_audit_test_run.step);
    const event_diagnosis = b.addExecutable(.{ .name = "diagnose-native-events", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/diagnose_native_events.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseFast,
    }) });
    event_diagnosis.step.dependOn(&verify_file_audit.step);
    const event_diagnosis_run = b.addRunArtifact(event_diagnosis);
    event_diagnosis_run.addPassthruArgs();
    event_diagnosis_run.has_side_effects = true;
    b.step("diagnose-native-events", "Diagnose an interrupted native-event prefix without authorizing deletion").dependOn(&event_diagnosis_run.step);
    const event_diagnosis_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/diagnose_native_events.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    event_diagnosis_tests.step.dependOn(&verify_file_audit.step);
    const event_diagnosis_test_run = b.addRunArtifact(event_diagnosis_tests);
    event_diagnosis_test_run.has_side_effects = true;
    b.step("test-native-event-diagnosis", "Check complete, interrupted, corrupt and unterminated trace diagnoses").dependOn(&event_diagnosis_test_run.step);
    const inbox206_descriptor_identity_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zllvm_inbox206_materialize.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const inbox206_descriptor_identity_test_step = b.step(
        "test-inbox206-descriptor-identity",
        "Run the private INBOX-206 descriptor identity tests",
    );
    const inbox206_descriptor_identity_test_run = b.addRunArtifact(inbox206_descriptor_identity_tests);
    inbox206_descriptor_identity_test_step.dependOn(&inbox206_descriptor_identity_test_run.step);
    const inbox206_path_b_child = b.addExecutable(.{
        .name = "zllvm-inbox206-path-b-synthetic-child",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zllvm_inbox206_materialize.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const inbox206_path_b_run = b.addRunArtifact(inbox206_path_b_child);
    inbox206_path_b_run.addArg("--path-b-self-test");
    const inbox206_path_b_step = b.step(
        "test-inbox206-path-b-real-process",
        "Run private INBOX-206 tests and the Path-B standard-process synthetic receipt slice",
    );
    inbox206_path_b_step.dependOn(&inbox206_descriptor_identity_test_run.step);
    inbox206_path_b_step.dependOn(&inbox206_path_b_run.step);
    addToolStepWithArgs(b, "stage2-pressure-diagnostic", "Write generic-CFG stage-two pressure diagnostics for one IR function", "src/stage2_pressure_diagnostic.zig");
    addToolStep(b, "distribution-no-llvm", "Run the selected no-LLVM-codegen distribution subset", "tools/run_distribution_no_llvm_codegen_subset.zig");
    addToolStep(b, "distribution-boundary", "Run conservative distribution boundary gates", "tools/run_distribution_boundary_gates.zig");
    addToolStepWithArgs(b, "distribution-native-link", "Run selected native Zig linker handoff gates", "tools/run_distribution_native_link_m5.zig");
    addToolStepWithArgs(b, "distribution-native-link-object-inspection", "Inspect z_llvm ELF objects before Zig native linker handoff", "tools/run_native_link_object_inspection.zig");
    addToolStep(b, "distribution-zig-source-native-link", "Run selected Zig source to z_llvm object to native-link executable gate", "tools/run_distribution_zig_source_native_link.zig");
    addToolStep(b, "distribution-zig-integrated-object", "Run patched Zig integrated z_llvm object-emission gate", "tools/run_distribution_zig_integrated_object.zig");
    addToolStepWithArgs(b, "distribution-zig-integrated-exe", "Run patched Zig integrated z_llvm executable syscall gate", "tools/run_distribution_zig_integrated_exe.zig");
    addToolStepWithFixedAndUserArgs(b, "distribution-zig-integrated-preopt", "Run patched Zig integrated preopt z_llvm optimizer/object-emission gate", "tools/run_distribution_zig_integrated_object.zig", &.{"--pipeline=preopt"});
    addToolStepWithFixedAndUserArgs(b, "distribution-zig-ir-writer-tiny-scalar", "Run the first selected Zig-owned textual IR writer gate", "tools/run_distribution_zig_integrated_object.zig", &.{ "--ir-writer", "--case=releasefast_tiny_scalar" });
    addToolStepWithFixedAndUserArgs(b, "distribution-zig-ir-writer", "Run selected Zig-owned textual IR writer integration gate", "tools/run_distribution_zig_integrated_object.zig", &.{"--ir-writer"});
    addToolStep(b, "distribution-x86_64-selected-zllvm", "Run compact selected x86_64 z_llvm replacement gate", "tools/run_distribution_x86_64_selected_zllvm.zig");
    addToolStepWithFixedAndUserArgs(b, "distribution-x86_64-source-backed-structured", "Run broad x86_64 release source-backed structured-direct gate", "tools/run_distribution_zig_integrated_object.zig", &.{"--source-backed-broad"});
    addToolStepWithFixedAndUserArgs(b, "distribution-zig-source-structured-direct", "Run x86_64 release source-wrapper structured-direct gate without case-id ownership", "tools/run_distribution_zig_integrated_object.zig", &.{"--source-wrapper-dispatch"});
    addToolStepWithFixedAndUserArgs(b, "distribution-x86_64-release-source-owned", "Run x86_64 release source-owned semantic structured-direct gate", "tools/run_distribution_zig_integrated_object.zig", &.{"--release-source-owned"});
    const distribution_zig_air_inventory = b.addExecutable(.{
        .name = "distribution_zig_air_inventory",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/distribution_zig_air_inventory.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    const distribution_zig_air_inventory_step = b.step(
        "distribution-zig-air-inventory",
        "Inventory x86_64 release Zig distribution AIR visibility without requiring lowering or codegen",
    );
    const distribution_zig_air_inventory_run = b.addRunArtifact(distribution_zig_air_inventory);
    distribution_zig_air_inventory_run.addPassthruArgs();
    distribution_zig_air_inventory_step.dependOn(&distribution_zig_air_inventory_run.step);
    const uncurated_air_gate = b.addExecutable(.{
        .name = "uncurated_air_gate",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/uncurated_air_gate.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });

    const uncurated_air_specs = [_]UncuratedAirGateSpec{
        .{ .name = "distribution-zig-air-uncurated-releasefast", .description = "Discover and generically lower uncurated x86_64 ReleaseFast Zig AIR" },
        .{ .name = "distribution-zig-air-uncurated-releasesafe", .description = "Discover and generically lower uncurated x86_64 ReleaseSafe Zig AIR", .mode = .ReleaseSafe },
        .{ .name = "distribution-zig-air-uncurated-releasesmall", .description = "Discover and generically lower uncurated x86_64 ReleaseSmall Zig AIR", .mode = .ReleaseSmall },

        .{ .name = "distribution-zig-air-uncurated-releasefast-broad", .description = "Discover and generically lower broad uncurated x86_64 ReleaseFast Zig AIR", .mode = .ReleaseFast, .corpus = .broad },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-broad", .description = "Discover and generically lower broad uncurated x86_64 ReleaseSafe Zig AIR progress", .mode = .ReleaseSafe, .corpus = .broad },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-broad", .description = "Discover and generically lower broad uncurated x86_64 ReleaseSmall Zig AIR progress", .mode = .ReleaseSmall, .corpus = .broad },
        .{ .name = "distribution-zig-air-uncurated-releasefast-broad-object", .description = "Emit z_llvm ELF objects for broad uncurated x86_64 ReleaseFast Zig AIR progress accounting", .mode = .ReleaseFast, .corpus = .broad, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-broad-object", .description = "Emit z_llvm ELF objects for broad uncurated x86_64 ReleaseSafe Zig AIR progress accounting", .mode = .ReleaseSafe, .corpus = .broad, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-broad-object", .description = "Emit z_llvm ELF objects for broad uncurated x86_64 ReleaseSmall Zig AIR progress accounting", .mode = .ReleaseSmall, .corpus = .broad, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasefast-broad-object-inspection", .description = "Inspect broad uncurated x86_64 ReleaseFast real-AIR ELF objects with readelf/objdump", .mode = .ReleaseFast, .corpus = .broad, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-broad-object-inspection", .description = "Inspect broad uncurated x86_64 ReleaseSafe real-AIR ELF objects with readelf/objdump", .mode = .ReleaseSafe, .corpus = .broad, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-broad-object-inspection", .description = "Inspect broad uncurated x86_64 ReleaseSmall real-AIR ELF objects with readelf/objdump", .mode = .ReleaseSmall, .corpus = .broad, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasefast-broad-native-link", .description = "Link broad uncurated x86_64 ReleaseFast real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseFast, .corpus = .broad, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-broad-native-link", .description = "Link broad uncurated x86_64 ReleaseSmall real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseSmall, .corpus = .broad, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasefast-broad-executable", .description = "Run stable C-ABI executable probes for broad uncurated x86_64 ReleaseFast real-AIR objects", .mode = .ReleaseFast, .corpus = .broad, .variant = .executable_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-broad-executable", .description = "Run stable C-ABI executable probes for broad uncurated x86_64 ReleaseSafe real-AIR objects", .mode = .ReleaseSafe, .corpus = .broad, .variant = .executable_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-broad-executable", .description = "Run stable C-ABI executable probes for broad uncurated x86_64 ReleaseSmall real-AIR objects", .mode = .ReleaseSmall, .corpus = .broad, .variant = .executable_progress },

        .{ .name = "distribution-zig-air-uncurated-releasefast-expanded", .description = "Discover and lower the expanded x86_64 ReleaseFast Zig AIR frontier corpus", .mode = .ReleaseFast, .corpus = .expanded },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-expanded", .description = "Discover and lower the expanded x86_64 ReleaseSafe Zig AIR frontier corpus", .mode = .ReleaseSafe, .corpus = .expanded },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-expanded", .description = "Discover and lower the expanded x86_64 ReleaseSmall Zig AIR frontier corpus", .mode = .ReleaseSmall, .corpus = .expanded },
        .{ .name = "distribution-zig-air-uncurated-releasefast-expanded-object", .description = "Emit z_llvm ELF objects for expanded uncurated x86_64 ReleaseFast Zig AIR progress accounting", .mode = .ReleaseFast, .corpus = .expanded, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-expanded-object", .description = "Emit z_llvm ELF objects for expanded uncurated x86_64 ReleaseSafe Zig AIR progress accounting", .mode = .ReleaseSafe, .corpus = .expanded, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-expanded-object", .description = "Emit z_llvm ELF objects for expanded uncurated x86_64 ReleaseSmall Zig AIR progress accounting", .mode = .ReleaseSmall, .corpus = .expanded, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasefast-expanded-object-inspection", .description = "Inspect expanded uncurated x86_64 ReleaseFast real-AIR ELF objects with readelf/objdump", .mode = .ReleaseFast, .corpus = .expanded, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-expanded-object-inspection", .description = "Inspect expanded uncurated x86_64 ReleaseSafe real-AIR ELF objects with readelf/objdump", .mode = .ReleaseSafe, .corpus = .expanded, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-expanded-object-inspection", .description = "Inspect expanded uncurated x86_64 ReleaseSmall real-AIR ELF objects with readelf/objdump", .mode = .ReleaseSmall, .corpus = .expanded, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasefast-expanded-native-link", .description = "Link expanded uncurated x86_64 ReleaseFast real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseFast, .corpus = .expanded, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-expanded-native-link", .description = "Link expanded uncurated x86_64 ReleaseSafe real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseSafe, .corpus = .expanded, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-expanded-native-link", .description = "Link expanded uncurated x86_64 ReleaseSmall real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseSmall, .corpus = .expanded, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasefast-expanded-executable", .description = "Run stable C-ABI executable probes for expanded uncurated x86_64 ReleaseFast real-AIR objects", .mode = .ReleaseFast, .corpus = .expanded, .variant = .executable_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-expanded-executable", .description = "Run stable C-ABI executable probes for expanded uncurated x86_64 ReleaseSafe real-AIR objects", .mode = .ReleaseSafe, .corpus = .expanded, .variant = .executable_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-expanded-executable", .description = "Run stable C-ABI executable probes for expanded uncurated x86_64 ReleaseSmall real-AIR objects", .mode = .ReleaseSmall, .corpus = .expanded, .variant = .executable_progress },

        .{ .name = "distribution-zig-air-uncurated-releasefast-scale", .description = "Discover, lower, and emit objects for the scale x86_64 ReleaseFast Zig AIR frontier corpus", .mode = .ReleaseFast, .corpus = .scale, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-scale", .description = "Discover, lower, and emit objects for the scale x86_64 ReleaseSafe Zig AIR frontier corpus", .mode = .ReleaseSafe, .corpus = .scale, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-scale", .description = "Discover, lower, and emit objects for the scale x86_64 ReleaseSmall Zig AIR frontier corpus", .mode = .ReleaseSmall, .corpus = .scale, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasefast-scale-object-inspection", .description = "Inspect scale uncurated x86_64 ReleaseFast real-AIR ELF objects with readelf/objdump", .mode = .ReleaseFast, .corpus = .scale, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-scale-object-inspection", .description = "Inspect scale uncurated x86_64 ReleaseSafe real-AIR ELF objects with readelf/objdump", .mode = .ReleaseSafe, .corpus = .scale, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-scale-object-inspection", .description = "Inspect scale uncurated x86_64 ReleaseSmall real-AIR ELF objects with readelf/objdump", .mode = .ReleaseSmall, .corpus = .scale, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasefast-scale-native-link", .description = "Link scale uncurated x86_64 ReleaseFast real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseFast, .corpus = .scale, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-scale-native-link", .description = "Link scale uncurated x86_64 ReleaseSafe real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseSafe, .corpus = .scale, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-scale-native-link", .description = "Link scale uncurated x86_64 ReleaseSmall real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseSmall, .corpus = .scale, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasefast-scale-executable", .description = "Run stable C-ABI executable probes for scale uncurated x86_64 ReleaseFast real-AIR objects", .mode = .ReleaseFast, .corpus = .scale, .variant = .executable_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-scale-executable", .description = "Run stable C-ABI executable probes for scale uncurated x86_64 ReleaseSafe real-AIR objects", .mode = .ReleaseSafe, .corpus = .scale, .variant = .executable_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-scale-executable", .description = "Run stable C-ABI executable probes for scale uncurated x86_64 ReleaseSmall real-AIR objects", .mode = .ReleaseSmall, .corpus = .scale, .variant = .executable_progress },

        .{ .name = "distribution-zig-air-uncurated-releasefast-frontier", .description = "Discover, lower, and emit objects for the frontier x86_64 ReleaseFast Zig AIR corpus", .mode = .ReleaseFast, .corpus = .frontier, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-frontier", .description = "Discover, lower, and emit objects for the frontier x86_64 ReleaseSafe Zig AIR corpus", .mode = .ReleaseSafe, .corpus = .frontier, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-frontier", .description = "Discover, lower, and emit objects for the frontier x86_64 ReleaseSmall Zig AIR corpus", .mode = .ReleaseSmall, .corpus = .frontier, .variant = .object_progress },
        .{ .name = "distribution-zig-air-uncurated-releasefast-frontier-object-inspection", .description = "Inspect frontier uncurated x86_64 ReleaseFast real-AIR ELF objects with readelf/objdump", .mode = .ReleaseFast, .corpus = .frontier, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-frontier-object-inspection", .description = "Inspect frontier uncurated x86_64 ReleaseSafe real-AIR ELF objects with readelf/objdump", .mode = .ReleaseSafe, .corpus = .frontier, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-frontier-object-inspection", .description = "Inspect frontier uncurated x86_64 ReleaseSmall real-AIR ELF objects with readelf/objdump", .mode = .ReleaseSmall, .corpus = .frontier, .variant = .object_inspection },
        .{ .name = "distribution-zig-air-uncurated-releasefast-frontier-native-link", .description = "Link frontier uncurated x86_64 ReleaseFast real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseFast, .corpus = .frontier, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-frontier-native-link", .description = "Link frontier uncurated x86_64 ReleaseSafe real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseSafe, .corpus = .frontier, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-frontier-native-link", .description = "Link frontier uncurated x86_64 ReleaseSmall real-AIR objects with Zig native linker progress accounting", .mode = .ReleaseSmall, .corpus = .frontier, .variant = .native_link_progress },
        .{ .name = "distribution-zig-air-uncurated-releasefast-frontier-executable", .description = "Run stable C-ABI executable probes for frontier uncurated x86_64 ReleaseFast real-AIR objects", .mode = .ReleaseFast, .corpus = .frontier, .variant = .executable_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesafe-frontier-executable", .description = "Run stable C-ABI executable probes for frontier uncurated x86_64 ReleaseSafe real-AIR objects", .mode = .ReleaseSafe, .corpus = .frontier, .variant = .executable_progress },
        .{ .name = "distribution-zig-air-uncurated-releasesmall-frontier-executable", .description = "Run stable C-ABI executable probes for frontier uncurated x86_64 ReleaseSmall real-AIR objects", .mode = .ReleaseSmall, .corpus = .frontier, .variant = .executable_progress },
    };
    for (uncurated_air_specs) |spec| _ = addUncuratedAirGate(b, uncurated_air_gate, spec);

    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-zig-air-uncurated-release",
        .description = "Run uncurated x86_64 release Zig AIR gates for ReleaseFast, ReleaseSafe, and ReleaseSmall",
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-zig-air-uncurated-release-broad-finish",
        .description = "Strict finish-line gate for broad x86_64 ReleaseFast/ReleaseSafe/ReleaseSmall typed AIR v2 ownership and object emission",
        .corpus = .broad,
        .variant = .strict_finish,
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-air-release-broad",
        .description = "Strict broad x86_64 release real-AIR optimizer/object/native-link/executable milestone gate",
        .corpus = .broad,
        .variant = .executable_strict_finish,
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-air-release-expanded",
        .description = "Strict expanded x86_64 release real-AIR optimizer/object/native-link/executable milestone gate",
        .corpus = .expanded,
        .variant = .executable_strict_finish,
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-air-release-scale",
        .description = "Scale x86_64 release real-AIR optimizer/object/native-link/executable progress gate",
        .corpus = .scale,
        .variant = .object_executable_progress,
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-air-release-scale-finish",
        .description = "Strict scale x86_64 release real-AIR optimizer/object/native-link/executable milestone gate",
        .corpus = .scale,
        .variant = .executable_strict_finish,
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-air-release-frontier",
        .description = "Strict frontier x86_64 release real-AIR optimizer/object/native-link/executable milestone gate",
        .corpus = .frontier,
        .variant = .executable_strict_finish,
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-air-release-frontier-boundaries",
        .description = "Expected fail-closed x86_64 release frontier ABI boundary gate for varargs and vectors",
        .corpus = .frontier_boundaries,
        .variant = .abi_boundary_expectations,
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-zig-air-uncurated-release-expanded-finish",
        .description = "Strict finish-line gate for expanded x86_64 ReleaseFast/ReleaseSafe/ReleaseSmall typed AIR v2 ownership and object emission",
        .corpus = .expanded,
        .variant = .strict_finish,
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-zig-air-uncurated-release-scale",
        .description = "Run scale x86_64 ReleaseFast/ReleaseSafe/ReleaseSmall typed AIR frontier object-progress gates",
        .corpus = .scale,
        .variant = .object_progress,
    });
    _ = addUncuratedAirTripleGate(b, uncurated_air_gate, .{
        .name = "distribution-zig-air-uncurated-release-frontier",
        .description = "Run frontier x86_64 ReleaseFast/ReleaseSafe/ReleaseSmall typed AIR object-progress gates",
        .corpus = .frontier,
        .variant = .object_progress,
    });

    addToolStep(b, "distribution-native-link-boundary2", "Run broad x86_64 native-link boundary accounting gate", "tools/run_distribution_native_link_boundary2.zig");
    addToolStepWithArgs(b, "probe-native-linker", "Probe selected local objects against Zig native linker acceptance", "tools/probe_native_linker_compatibility.zig");
    addToolStepWithArgs(b, "probe-native-linker-broad", "Probe broad optimized IR directories for native Zig linker link-only acceptance", "tools/probe_native_linker_broad.zig");
    addToolStepWithFixedArgs(b, "distribution-native-link-releasefast", "Run selected ReleaseFast native Zig linker handoff gates", "tools/run_distribution_native_link_m5.zig", &.{"--mode=ReleaseFast"});
    addToolStepWithFixedArgs(b, "distribution-native-link-releasesafe", "Run selected ReleaseSafe native Zig linker handoff gates", "tools/run_distribution_native_link_m5.zig", &.{"--mode=ReleaseSafe"});
    addToolStepWithFixedArgs(b, "distribution-native-link-releasesmall", "Run selected ReleaseSmall native Zig linker handoff gates", "tools/run_distribution_native_link_m5.zig", &.{"--mode=ReleaseSmall"});
    addToolStepWithFixedArgs(b, "distribution-native-link-debug", "Run selected Debug native Zig linker handoff gates", "tools/run_distribution_native_link_m5.zig", &.{"--mode=Debug"});
    addToolStepWithFixedArgs(b, "probe-native-linker-releasefast", "Probe selected ReleaseFast objects against Zig native linker acceptance", "tools/probe_native_linker_compatibility.zig", &.{"--mode=ReleaseFast"});
    addToolStepWithFixedArgs(b, "probe-native-linker-releasesafe", "Probe selected ReleaseSafe objects against Zig native linker acceptance", "tools/probe_native_linker_compatibility.zig", &.{"--mode=ReleaseSafe"});
    addToolStepWithFixedArgs(b, "probe-native-linker-releasesmall", "Probe selected ReleaseSmall objects against Zig native linker acceptance", "tools/probe_native_linker_compatibility.zig", &.{"--mode=ReleaseSmall"});
    addToolStepWithFixedArgs(b, "probe-native-linker-debug", "Probe selected Debug objects against Zig native linker acceptance", "tools/probe_native_linker_compatibility.zig", &.{"--mode=Debug"});
    addToolStepWithFixedArgs(b, "distribution-musl-object", "Run selected x86_64 musl object subset gates", "tools/run_distribution_x86_64_musl_subset.zig", &.{"--mode=object"});
    addToolStepWithFixedArgs(b, "distribution-musl-executable", "Run selected x86_64 musl executable subset gates", "tools/run_distribution_x86_64_musl_subset.zig", &.{"--mode=executable"});
    addToolStepWithArgs(b, "probe-distribution-objects", "Run object-probe automation; pass arguments after --", "tools/probe_distribution_objects.zig");
    addToolStepWithArgs(b, "capture-zig-ir", "Capture Zig-emitted LLVM IR; pass arguments after --", "tools/capture_zig_ir.zig");
}

fn addToolStep(b: *std.Build, name: []const u8, description: []const u8, tool: []const u8) void {
    const run_cmd = b.addSystemCommand(&.{ b.graph.zig_exe, "run", tool });
    const step = b.step(name, description);
    step.dependOn(&run_cmd.step);
}

fn addToolStepWithFixedArgs(
    b: *std.Build,
    name: []const u8,
    description: []const u8,
    tool: []const u8,
    args: []const []const u8,
) void {
    const run_cmd = b.addSystemCommand(&.{ b.graph.zig_exe, "run", tool, "--" });
    run_cmd.addArgs(args);
    const step = b.step(name, description);
    step.dependOn(&run_cmd.step);
}

fn addToolStepWithArgs(b: *std.Build, name: []const u8, description: []const u8, tool: []const u8) void {
    const run_cmd = b.addSystemCommand(&.{ b.graph.zig_exe, "run", tool, "--" });
    run_cmd.addPassthruArgs();
    const step = b.step(name, description);
    step.dependOn(&run_cmd.step);
}

fn addToolStepWithFixedAndUserArgs(
    b: *std.Build,
    name: []const u8,
    description: []const u8,
    tool: []const u8,
    fixed_args: []const []const u8,
) void {
    const run_cmd = b.addSystemCommand(&.{ b.graph.zig_exe, "run", tool, "--" });
    run_cmd.addArgs(fixed_args);
    run_cmd.addPassthruArgs();
    const step = b.step(name, description);
    step.dependOn(&run_cmd.step);
}

const UncuratedAirVariant = enum {
    discovery,
    object_progress,
    object_inspection,
    native_link_progress,
    executable_progress,
    object_executable_progress,
    strict_finish,
    executable_strict_finish,
    abi_boundary_expectations,

    fn addArgs(self: UncuratedAirVariant, run_cmd: *std.Build.Step.Run) void {
        switch (self) {
            .discovery => {},
            .object_progress => run_cmd.addArg("--object-progress"),
            .object_inspection => run_cmd.addArg("--object-inspection"),
            .native_link_progress => run_cmd.addArg("--native-link-progress"),
            .executable_progress => run_cmd.addArg("--executable-progress"),
            .object_executable_progress => {
                run_cmd.addArg("--object-progress");
                run_cmd.addArg("--executable-progress");
            },
            .strict_finish => {
                run_cmd.addArg("--object-progress");
                run_cmd.addArg("--strict-finish");
            },
            .executable_strict_finish => {
                run_cmd.addArg("--object-progress");
                run_cmd.addArg("--executable-progress");
                run_cmd.addArg("--strict-finish");
            },
            .abi_boundary_expectations => run_cmd.addArg("--abi-boundary-expectations"),
        }
    }
};

const UncuratedAirMode = enum {
    ReleaseFast,
    ReleaseSafe,
    ReleaseSmall,

    fn addArg(self: UncuratedAirMode, run_cmd: *std.Build.Step.Run) void {
        run_cmd.addArg(switch (self) {
            .ReleaseFast => "--mode=ReleaseFast",
            .ReleaseSafe => "--mode=ReleaseSafe",
            .ReleaseSmall => "--mode=ReleaseSmall",
        });
    }
};

const UncuratedAirCorpus = enum {
    broad,
    expanded,
    scale,
    frontier,
    frontier_boundaries,

    fn addArg(self: UncuratedAirCorpus, run_cmd: *std.Build.Step.Run) void {
        run_cmd.addArg(switch (self) {
            .broad => "--corpus=broad",
            .expanded => "--corpus=expanded",
            .scale => "--corpus=scale",
            .frontier => "--corpus=frontier",
            .frontier_boundaries => "--corpus=frontier-boundaries",
        });
    }
};

const UncuratedAirGateSpec = struct {
    name: []const u8,
    description: []const u8,
    mode: ?UncuratedAirMode = null,
    corpus: ?UncuratedAirCorpus = null,
    variant: UncuratedAirVariant = .discovery,
};

fn addUncuratedAirGate(
    b: *std.Build,
    uncurated_air_gate: *std.Build.Step.Compile,
    spec: UncuratedAirGateSpec,
) *std.Build.Step {
    const run_cmd = b.addRunArtifact(uncurated_air_gate);
    addUncuratedAirArgs(run_cmd, spec);
    const step = b.step(spec.name, spec.description);
    step.dependOn(&run_cmd.step);
    return step;
}

fn addUncuratedAirTripleGate(
    b: *std.Build,
    uncurated_air_gate: *std.Build.Step.Compile,
    spec: UncuratedAirGateSpec,
) *std.Build.Step {
    const run_cmd = b.addRunArtifact(uncurated_air_gate);
    run_cmd.stdio = .inherit;
    run_cmd.addArg("--all-release-modes");
    addUncuratedAirArgs(run_cmd, .{
        .name = spec.name,
        .description = spec.description,
        .corpus = spec.corpus,
        .variant = spec.variant,
    });
    const step = b.step(spec.name, spec.description);
    step.dependOn(&run_cmd.step);
    return step;
}

fn addUncuratedAirArgs(run_cmd: *std.Build.Step.Run, spec: UncuratedAirGateSpec) void {
    if (spec.mode) |mode| mode.addArg(run_cmd);
    if (spec.corpus) |corpus| corpus.addArg(run_cmd);
    spec.variant.addArgs(run_cmd);
}
