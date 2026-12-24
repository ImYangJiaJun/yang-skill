# gate_checks native CLI tests (native self-test + argument handling parity).

test_gate_self_test() {
    run_tool gate_checks --self-test
    assert_exit "gate self-test exit" 0 "$RUN_EXIT"
    assert_contains "gate self-test output" "$RUN_OUT" "gate_checks self-test: OK"
}

test_gate_help() {
    run_tool gate_checks --help
    assert_exit "gate --help exit" 0 "$RUN_EXIT"
    assert_contains "gate --help usage" "$RUN_OUT" "usage: gate_checks.py [-h] [--self-test]"
    assert_eq "gate --help stderr" "" "$RUN_ERR"
}

test_gate_invalid_arguments() {
    run_tool gate_checks --bogus
    assert_exit "gate unknown arg exit" 2 "$RUN_EXIT"
    assert_contains "gate unknown arg stderr" "$RUN_ERR" "unrecognized arguments: --bogus"
    assert_eq "gate unknown arg stdout" "" "$RUN_OUT"

    run_tool gate_checks --self-test=x
    assert_exit "gate explicit self-test arg exit" 2 "$RUN_EXIT"
    assert_contains "gate explicit self-test arg stderr" "$RUN_ERR" "argument --self-test: ignored explicit argument 'x'"

    run_tool gate_checks --self-test extra
    assert_exit "gate extra positional exit" 2 "$RUN_EXIT"
    assert_contains "gate extra positional stderr" "$RUN_ERR" "unrecognized arguments: extra"
}

test_gate_no_arguments_prints_usage_and_fails() {
    run_tool gate_checks
    assert_exit "gate no args exit" 2 "$RUN_EXIT"
    assert_contains "gate no args stdout" "$RUN_OUT" "usage: gate_checks.py [-h] [--self-test]"
    assert_eq "gate no args stderr" "" "$RUN_ERR"
}

begin_suite gate_checks
run_test gate_self_test test_gate_self_test
run_test gate_help test_gate_help
run_test gate_invalid_arguments test_gate_invalid_arguments
run_test gate_no_arguments test_gate_no_arguments_prints_usage_and_fails
end_suite
