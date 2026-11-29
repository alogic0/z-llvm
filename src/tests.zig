const std = @import("std");
comptime {
    _ = @import("codegen/x86_64/variable_frame.zig");
    _ = @import("codegen/x86_64/generic_cfg/dynamic_stack.zig");
    _ = @import("mc/dynamic_stack.zig");
    _ = @import("codegen/x86_64/generic_cfg/constrained_fp.zig");
    _ = @import("codegen/x86_64/generic_cfg/rewrite_builder_tests.zig");
    _ = @import("tests/byte_range.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_aggregate_object_tests.zig");
    _ = @import("tests/padded_gep_alias.zig");
    _ = @import("mc/gnu_assembly.zig");
    _ = @import("tests/module_layout.zig");
    _ = @import("tests/module_layout_analysis.zig");
}
comptime {
    _ = @import("tests/table_contracts.zig");
}
comptime {
    _ = @import("tests/value_use_names.zig");
}
comptime {
    _ = @import("tests/vector_combine_uses.zig");
    _ = @import("tests/optional_pointer_composition.zig");
}
comptime {
    _ = @import("codegen/x86_64/vector_facts.zig");
    _ = @import("codegen/x86_64/generic_cfg/floating_vector_views.zig");
    _ = @import("ir/inline_asm_attrs_tests.zig");
    _ = @import("tests/fast_math_cancellation.zig");
}
comptime {
    _ = @import("analysis/direct_symbol_closure_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/memory_bytes_tests.zig");
}

test {
    _ = @import("codegen/x86_64/generic_cfg/limb_integers_tests.zig");
}
comptime {
    _ = @import("codegen/x86_64/generic_cfg/fp_frame_preservation_tests.zig");
}
comptime {
    _ = @import("codegen/x86_64/module_asm_aliases_tests.zig");
}
comptime {
    _ = @import("ir/wide_integers_tests.zig");
}
comptime {
    _ = @import("codegen/x86_64/generic_cfg/variadic_values_tests.zig");
}
comptime {
    _ = @import("codegen/x86_64/generic_cfg/floating_atomics_tests.zig");
}

comptime {
    _ = @import("ir/vector_constant.zig");
    _ = @import("codegen/x86_64/generic_cfg/prefetch_hints_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/half_classification.zig");
    _ = @import("codegen/x86_64/generic_cfg/floating_remainders.zig");
    _ = @import("codegen/x86_64/generic_cfg/extended80_arithmetic.zig");
    _ = @import("codegen/x86_64/generic_cfg/extended80_conversions.zig");
    _ = @import("codegen/x86_64/generic_cfg/half_math_intrinsics.zig");
    _ = @import("codegen/x86_64/generic_cfg/extended_math_intrinsics.zig");
    _ = @import("codegen/x86_64/generic_cfg/scalar_integer_conversions_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/floating_extended80_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/floating_arithmetic_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/stack_object_addresses_tests.zig");
    _ = @import("codegen/x86_64/direct_callees.zig");
    _ = @import("codegen/x86_64/generic_cfg/integer_intrinsics_frontier_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_accumulator_transaction_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_frame_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/frame_compaction_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/stack_lifetimes_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/machine_stack_homes_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/medium_frame_compaction_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_state_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_address_dependencies_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_scalar_tests.zig");
    _ = @import("codegen/x86_64/sysv_abi.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_calls_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_cfg_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/source_guard/split_policy_tests.zig");
    _ = @import("selection_census.zig");
    _ = @import("codegen/x86_64/generic_cfg/narrow_freeze_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/pointer_freeze_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/samesign_comparison_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/checked_multiply_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/vector_fp_cast_tests.zig");
    _ = @import("tests/ir_compiler_boundaries.zig");
    _ = @import("tests/ir_packed_structures.zig");
    _ = @import("compilation_profile.zig");
    _ = @import("codegen/x86_64/generic_cfg/optional_legalization.zig");
    _ = @import("codegen/x86_64/generic_cfg/stage2_planning.zig");
    _ = @import("codegen/x86_64/generic_cfg/switch_phi_edges_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/indirect_phi_slots_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/rewrite_candidate_tests.zig");
    _ = @import("zig_air_atomic_exchange_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_value_use_transaction_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/parallel_transfer_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/indirect_branches_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/aligned_stack_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/integer_vectors_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/integer_memory_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/compare_cycle_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/pair_memory_tests.zig");
    _ = @import("tests/compilation.zig");
    _ = @import("codegen/x86_64/generic_cfg/wide_integer_forms_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/semantic_normalization_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/call_values_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/select_values_tests.zig");
    _ = @import("codegen/x86_64/inline_asm_tests.zig");
    _ = @import("codegen/x86_64/stack_guard.zig");
    _ = @import("codegen/x86_64/generic_cfg/pair_arithmetic_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/constant_pair_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/flag_pair_values_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/frontier_views_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/value_use/actions/scalar_immediate_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/pointer_values_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/address_flow_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/call_contracts_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/accumulator_store_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/integer_forms_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/narrow_abi_tests.zig");
    _ = @import("air_export_cache.zig");
    _ = @import("codegen/x86_64/symbol_address.zig");
    _ = @import("mc/global_data.zig");
    _ = @import("mc/elf.zig");
    _ = @import("mc/dwarf_lines.zig");
    _ = @import("codegen/x86_64/function_alignment.zig");
    _ = @import("codegen/x86_64/function_alignment_tests.zig");
    _ = @import("codegen/x86_64/match.zig");
    _ = @import("codegen/x86_64/generic_cfg/runtime_pair_pressure_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/floating_vectors_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/incoming_byval80.zig");
    _ = @import("codegen/x86_64/scalar_compare_wrappers.zig");
    _ = @import("codegen/x86_64/generic_cfg/composed_selector_memory.zig");
    _ = @import("codegen/x86_64/generic_cfg/word_pair_memory_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/padded_frame_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/aggregate_storage_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/scalar_forms_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/bounded_inline_asm.zig");
    _ = @import("codegen/x86_64/generic_cfg/switch_forms_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/atomic_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/indirect_stack_calls_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/stack_arguments.zig");
    _ = @import("codegen/x86_64/generic_cfg/integer_stack_abi_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/floating_payloads_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/general_stride_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/rax_load_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/constant_remainder_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/runtime_pointer_stack_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/integer_pointer_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/signed_nonnegative_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/type_layout_padding_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/global_memory_tests.zig");
    _ = @import("tests/correctness_checkpoint_native.zig");
    _ = @import("tests/composed_byte_loops.zig");
    _ = @import("tests/composed_memcpy.zig");
    _ = @import("tests/composed_memset.zig");
    _ = @import("tests/air_lowering.zig");
    _ = @import("tests/codegen_x86_64.zig");
    _ = @import("tests/codegen_x86_64_generic_cfg_selector.zig");
    _ = @import("tests/ir.zig");
    _ = @import("tests/ir_operands.zig");
    _ = @import("tests/ir_numeric_names.zig");
    _ = @import("tests/ir_identifiers.zig");
    _ = @import("tests/analysis_cfg_indexing.zig");
    _ = @import("tests/ir_parser_ownership.zig");
    _ = @import("tests/ir_parser_parameters.zig");
    _ = @import("tests/ir_instruction_ownership.zig");
    _ = @import("tests/optimizer_correctness.zig");
    _ = @import("tests/optimizer_review_boundaries.zig");
    _ = @import("tests/optimizer_checkpoint.zig");
    _ = @import("tests/integer_semantics.zig");
    _ = @import("tests/module_references.zig");
    _ = @import("tests/reference_attributes.zig");
    _ = @import("tests/reference_constants.zig");
    _ = @import("tests/reference_metadata.zig");
    _ = @import("tests/function_attrs_metadata.zig");
    _ = @import("tests/block_addresses.zig");
    _ = @import("tests/simplifycfg_names.zig");
    _ = @import("tests/globaldce_references.zig");
    _ = @import("tests/global_dependencies.zig");
    _ = @import("tests/adce_operands.zig");
    _ = @import("tests/verifier_allocation.zig");
    _ = @import("codegen/x86_64/generic_cfg/hardware_queries_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/intrinsic_attrs.zig");
    _ = @import("codegen/x86_64/generic_cfg/vector_tail_calls_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/optional_assembly_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/symbolic_roundtrip_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/floating_boolean_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/padded_floating_memory_tests.zig");
    _ = @import("codegen/x86_64/generic_cfg/unused_variadic_tests.zig");
}
