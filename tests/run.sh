#!/usr/bin/env bash
set -uo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
whitelist_command="${FILE_WHITELIST_COMMAND:-go run $repository_root}"

output_directory="$(mktemp -d)"
trap 'rm -rf "$output_directory"' EXIT

tests_passed=0
tests_failed=0
current_test_name=""
current_directory=""
last_stdout=""
last_stderr=""
last_exit_code=0

begin_test() {
    current_test_name="$1"
    current_directory="$(mktemp -d)"
}

end_test() {
    rm -rf "$current_directory"
}

report_failure() {
    tests_failed=$(( tests_failed + 1 ))
    printf 'FAIL %s\n' "$current_test_name"
    printf '     %s\n' "$1"
    printf '     exit=%s\n' "$last_exit_code"
    printf '     stdout: %s\n' "$(printf '%s' "$last_stdout" | tr '\n' '|')"
    printf '     stderr: %s\n' "$(printf '%s' "$last_stderr" | tr '\n' '|')"
}

report_success() {
    tests_passed=$(( tests_passed + 1 ))
    printf 'ok   %s\n' "$current_test_name"
}

write_file() {
    local relative_path="$1"
    local contents="$2"
    local full_path="$current_directory/$relative_path"
    mkdir -p "$(dirname "$full_path")"
    printf '%s' "$contents" > "$full_path"
}

run_whitelist() {
    git -C "$current_directory" init --quiet
    git -C "$current_directory" add -A > /dev/null 2>&1 || true
    local stdout_file="$output_directory/stdout"
    local stderr_file="$output_directory/stderr"
    set +e
    $whitelist_command --root "$current_directory" "$@" > "$stdout_file" 2> "$stderr_file"
    last_exit_code=$?
    set -e
    last_stdout="$(cat "$stdout_file")"
    last_stderr="$(cat "$stderr_file")"
}

run_whitelist_without_git() {
    local stdout_file="$output_directory/stdout"
    local stderr_file="$output_directory/stderr"
    set +e
    $whitelist_command --root "$current_directory" "$@" > "$stdout_file" 2> "$stderr_file"
    last_exit_code=$?
    set -e
    last_stdout="$(cat "$stdout_file")"
    last_stderr="$(cat "$stderr_file")"
}

run_whitelist_init() {
    git -C "$current_directory" init --quiet
    git -C "$current_directory" add -A > /dev/null 2>&1 || true
    local stdout_file="$output_directory/stdout"
    local stderr_file="$output_directory/stderr"
    set +e
    $whitelist_command init --root "$current_directory" "$@" > "$stdout_file" 2> "$stderr_file"
    last_exit_code=$?
    set -e
    last_stdout="$(cat "$stdout_file")"
    last_stderr="$(cat "$stderr_file")"
}

generated_whitelist() {
    cat "$current_directory/.file-whitelist"
}

assert_exit_and_generated_whitelist_contains() {
    if [[ $last_exit_code != "$1" ]]; then
        report_failure "expected exit $1"
    elif [[ "$(generated_whitelist)" != *"$2"* ]]; then
        report_failure "expected the generated whitelist to contain: $2"$'\n'"     generated: $(generated_whitelist | tr '\n' '|')"
    else
        report_success
    fi
}

assert_exit_and_generated_whitelist_lacks() {
    if [[ $last_exit_code != "$1" ]]; then
        report_failure "expected exit $1"
    elif [[ "$(generated_whitelist)" == *"$2"* ]]; then
        report_failure "expected the generated whitelist not to contain: $2"$'\n'"     generated: $(generated_whitelist | tr '\n' '|')"
    else
        report_success
    fi
}

assert_exit_and_stderr_lacks() {
    if [[ $last_exit_code != "$1" ]]; then
        report_failure "expected exit $1"
    elif [[ $last_stderr == *"$2"* ]]; then
        report_failure "expected stderr not to contain: $2"
    else
        report_success
    fi
}

assert_exit_code() {
    if [[ $last_exit_code == "$1" ]]; then
        report_success
    else
        report_failure "expected exit $1"
    fi
}

assert_exit_and_stdout_contains() {
    if [[ $last_exit_code != "$1" ]]; then
        report_failure "expected exit $1"
    elif [[ $last_stdout != *"$2"* ]]; then
        report_failure "expected stdout to contain: $2"
    else
        report_success
    fi
}

assert_exit_and_stdout_lacks() {
    if [[ $last_exit_code != "$1" ]]; then
        report_failure "expected exit $1"
    elif [[ $last_stdout == *"$2"* ]]; then
        report_failure "expected stdout not to contain: $2"
    else
        report_success
    fi
}

assert_exit_and_stderr_contains() {
    if [[ $last_exit_code != "$1" ]]; then
        report_failure "expected exit $1"
    elif [[ $last_stderr != *"$2"* ]]; then
        report_failure "expected stderr to contain: $2"
    else
        report_success
    fi
}

begin_test "a listed file passes"
write_file ".file-whitelist" $'.file-whitelist\njustfile\n'
write_file "justfile" $'check:\n'
run_whitelist
assert_exit_code 0
end_test

begin_test "an unlisted file is reported"
write_file ".file-whitelist" $'.file-whitelist\n'
write_file "stray.txt" $'text\n'
run_whitelist
assert_exit_and_stdout_contains 1 "stray.txt: not allowed by the whitelist"
end_test

begin_test "the whitelist must list itself"
write_file ".file-whitelist" $'justfile\n'
write_file "justfile" $'check:\n'
run_whitelist
assert_exit_and_stdout_contains 1 ".file-whitelist: not allowed by the whitelist"
end_test

begin_test "a directory with no children is a validation error"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n'
write_file "source/module.py" $'value = 1\n'
run_whitelist
assert_exit_and_stderr_contains 2 "Invalid directory on line 2: expected at least one child"
end_test

begin_test "anything below accepts a whole subtree"
write_file ".file-whitelist" $'.file-whitelist\nbuild/\n    **\n'
write_file "build/deep/nested/thing.bin" $'payload\n'
run_whitelist
assert_exit_code 0
end_test

begin_test "a nested whitelist can restrict further"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n    .file-whitelist\n    *.py\n'
write_file "source/.file-whitelist" $'.file-whitelist\nallowed.py\n'
write_file "source/allowed.py" $'value = 1\n'
write_file "source/rejected.py" $'value = 1\n'
run_whitelist
assert_exit_and_stdout_contains 1 "source/rejected.py: not allowed by the whitelist"
end_test

begin_test "a nested whitelist does not report what the parent allows"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n    .file-whitelist\n    *.py\n'
write_file "source/.file-whitelist" $'.file-whitelist\nallowed.py\n'
write_file "source/allowed.py" $'value = 1\n'
write_file "source/rejected.py" $'value = 1\n'
run_whitelist
assert_exit_and_stdout_lacks 1 "source/allowed.py"
end_test

begin_test "a nested whitelist cannot widen what the parent allows"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n    .file-whitelist\n    *.py\n'
write_file "source/.file-whitelist" $'.file-whitelist\n*.py\nsneaked.txt\n'
write_file "source/sneaked.txt" $'text\n'
write_file "source/kept.py" $'value = 1\n'
run_whitelist
assert_exit_and_stdout_contains 1 "source/sneaked.txt: not allowed by the whitelist"
end_test

begin_test "a nested whitelist applies under a parent that allowed the whole subtree"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n    **\n'
write_file "source/.file-whitelist" $'.file-whitelist\nallowed.py\n'
write_file "source/allowed.py" $'value = 1\n'
write_file "source/rejected.py" $'value = 1\n'
run_whitelist
assert_exit_and_stdout_contains 1 "source/rejected.py: not allowed by the whitelist"
end_test

begin_test "a nested whitelist governs alongside the one above it"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n    .file-whitelist\n    *.py\n'
write_file "source/.file-whitelist" $'.file-whitelist\n*.py\n'
write_file "source/module.py" $'value = 1\n'
write_file "source/notes.txt" $'note\n'
run_whitelist
assert_exit_and_stdout_contains 1 "source/notes.txt: not allowed by the whitelist"
end_test

begin_test "a missing whitelist is an error rather than a pass"
write_file "justfile" $'check:\n'
run_whitelist
assert_exit_and_stderr_contains 2 "no whitelist file"
end_test

begin_test "tabs are rejected"
write_file ".file-whitelist" $'tests/\n\t*.py\n'
run_whitelist
assert_exit_and_stderr_contains 2 "tabs are not allowed"
end_test

begin_test "indentation that is not a multiple of four is rejected"
write_file ".file-whitelist" $'tests/\n   *.py\n'
run_whitelist
assert_exit_and_stderr_contains 2 "Invalid indentation on line 2: found 3, expected a multiple of 4."
end_test

begin_test "skipping a level is rejected"
write_file ".file-whitelist" $'tests/\n        *.py\n'
run_whitelist
assert_exit_and_stderr_contains 2 "indented more than one level deeper"
end_test

begin_test "a slash in a name stands in for nesting"
write_file ".file-whitelist" $'.file-whitelist\nsrc/main/java/com/\n    Service.java\n'
write_file "src/main/java/com/Service.java" ""
run_whitelist
assert_exit_code 0
end_test

begin_test "a slashed name and the nested form describe the same tree"
write_file ".file-whitelist" $'.file-whitelist\nsrc/\n    main/\n        Service.java\n'
write_file "src/main/Service.java" ""
run_whitelist
assert_exit_code 0
end_test

begin_test "a name may not start with a slash"
write_file ".file-whitelist" $'/tests/\n    deep.sh\n'
run_whitelist
assert_exit_and_stderr_contains 2 "a name may not start with a slash"
end_test

begin_test "a name may not contain an empty path segment"
write_file ".file-whitelist" $'tests//deep/\n    file.sh\n'
run_whitelist
assert_exit_and_stderr_contains 2 "a name may not contain an empty path segment"
end_test

begin_test "a name may not contain a dot dot path segment"
write_file ".file-whitelist" $'tests/../escaped/\n    file.sh\n'
run_whitelist
assert_exit_and_stderr_contains 2 "a name may not contain . or .. as a path segment"
end_test

begin_test "a name may not contain a single dot path segment"
write_file ".file-whitelist" $'tests/./here/\n    file.sh\n'
run_whitelist
assert_exit_and_stderr_contains 2 "a name may not contain . or .. as a path segment"
end_test

begin_test "anything below a slashed name still accepts a whole subtree"
write_file ".file-whitelist" $'.file-whitelist\nsrc/main/\n    **\n'
write_file "src/main/java/com/Service.java" ""
run_whitelist
assert_exit_code 0
end_test

begin_test "a star segment crosses no directory boundary"
write_file ".file-whitelist" $'.file-whitelist\nsrc/\n    *.java\n'
write_file "src/nested/Service.java" ""
run_whitelist
assert_exit_and_stdout_contains 1 "src/nested/Service.java: not allowed by the whitelist"
end_test

begin_test "anything below matches a file directly inside the directory"
write_file ".file-whitelist" $'.file-whitelist\nsrc/\n    **/*.java\n'
write_file "src/Service.java" ""
run_whitelist
assert_exit_code 0
end_test

begin_test "anything below matches a file nested several levels down"
write_file ".file-whitelist" $'.file-whitelist\nsrc/\n    **/*.java\n'
write_file "src/main/java/com/Service.java" ""
run_whitelist
assert_exit_code 0
end_test

begin_test "anything below respects the extension it precedes"
write_file ".file-whitelist" $'.file-whitelist\nsrc/\n    **/*.java\n'
write_file "src/main/notes.txt" ""
run_whitelist
assert_exit_and_stdout_contains 1 "src/main/notes.txt: not allowed by the whitelist"
end_test

begin_test "a leading anything below matches at the root"
write_file ".file-whitelist" $'.file-whitelist\n**/*.java\n'
write_file "Service.java" ""
write_file "src/main/Other.java" ""
run_whitelist
assert_exit_code 0
end_test

begin_test "doubled stars inside a segment behave as one star"
write_file ".file-whitelist" $'.file-whitelist\nsrc/\n    **.java\n'
write_file "src/nested/Service.java" ""
run_whitelist
assert_exit_and_stdout_contains 1 "src/nested/Service.java: not allowed by the whitelist"
end_test

begin_test "a name containing a colon is rejected"
write_file ".file-whitelist" $'tests:\n'
run_whitelist
assert_exit_and_stderr_contains 2 "a name may not contain a colon"
end_test

begin_test "a file cannot have children"
write_file ".file-whitelist" $'justfile\n    *.py\n'
run_whitelist
assert_exit_and_stderr_contains 2 "is a file and cannot have children"
end_test

begin_test "anything below cannot have children"
write_file ".file-whitelist" $'tests/\n    **\n        *.py\n'
run_whitelist
assert_exit_and_stderr_contains 2 "** cannot have children"
end_test

begin_test "an unrecognised argument is rejected"
write_file ".file-whitelist" $'.file-whitelist\n'
run_whitelist --allow stray.txt
assert_exit_and_stderr_contains 2 "unrecognised argument --allow"
end_test

begin_test "the map argument is not accepted"
write_file ".file-whitelist" $'.file-whitelist\n'
run_whitelist --map .file-whitelist
assert_exit_and_stderr_contains 2 "unrecognised argument --map"
end_test

begin_test "a clean check prints nothing at all"
write_file ".file-whitelist" $'.file-whitelist\n'
run_whitelist
if [[ -z $last_stderr && -z $last_stdout ]]; then
    report_success
else
    report_failure "expected no output"
fi
end_test

begin_test "a rule matching no file is reported by default"
write_file ".file-whitelist" $'.file-whitelist\njustfile\n'
run_whitelist
assert_exit_and_stdout_contains 1 ".file-whitelist:2: justfile matches nothing"
end_test

begin_test "allow zero match rules suppresses rules that match no file"
write_file ".file-whitelist" $'.file-whitelist\njustfile\n'
run_whitelist --allow-zero-match-rules
assert_exit_code 0
end_test

begin_test "a nested directory with no children is a validation error"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n    nested/\n'
write_file "source/nested/module.py" $'value = 1\n'
run_whitelist
assert_exit_and_stderr_contains 2 "Invalid directory on line 3: expected at least one child"
end_test

begin_test "a gitignored file must be listed when git ignore is not used"
write_file ".file-whitelist" $'.file-whitelist\n.gitignore\n'
write_file ".gitignore" $'ignored.txt\n'
write_file "ignored.txt" $'text\n'
run_whitelist
assert_exit_and_stdout_contains 1 "ignored.txt: not allowed by the whitelist"
end_test

begin_test "use git ignore excludes a gitignored file"
write_file ".file-whitelist" $'.file-whitelist\n.gitignore\n'
write_file ".gitignore" $'ignored.txt\n'
write_file "ignored.txt" $'text\n'
run_whitelist --use-git-ignore
assert_exit_code 0
end_test

begin_test "use git ignore honours a gitignore deep in the tree"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n    .gitignore\n    kept.py\n'
write_file "source/.gitignore" $'ignored.py\n'
write_file "source/kept.py" $'value = 1\n'
write_file "source/ignored.py" $'value = 1\n'
run_whitelist --use-git-ignore
assert_exit_code 0
end_test

begin_test "a glob does not cross a directory separator"
write_file ".file-whitelist" $'.file-whitelist\n*.py\n'
write_file "module.py" $'value = 1\n'
write_file "source/nested.py" $'value = 1\n'
run_whitelist
assert_exit_and_stdout_contains 1 "source/nested.py: not allowed by the whitelist"
end_test

begin_test "a dot in a name is matched literally"
write_file ".file-whitelist" $'.file-whitelist\na.py\n'
write_file "a.py" $'value = 1\n'
write_file "axpy" $'value = 1\n'
run_whitelist
assert_exit_and_stdout_contains 1 "axpy: not allowed by the whitelist"
end_test

begin_test "a question mark matches exactly one character"
write_file ".file-whitelist" $'.file-whitelist\nv?.py\n'
write_file "v1.py" $'value = 1\n'
write_file "v10.py" $'value = 1\n'
run_whitelist
assert_exit_and_stdout_contains 1 "v10.py: not allowed by the whitelist"
end_test

begin_test "matching is case sensitive"
write_file ".file-whitelist" $'.file-whitelist\nMODULE.PY\n'
write_file "module.py" $'value = 1\n'
run_whitelist
assert_exit_and_stdout_contains 1 "module.py: not allowed by the whitelist"
end_test

begin_test "blank lines are ignored"
write_file ".file-whitelist" $'.file-whitelist\n\nsource/\n\n    *.py\n'
write_file "source/module.py" $'value = 1\n'
run_whitelist
assert_exit_code 0
end_test

begin_test "siblings after a nested block return to the outer level"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n    *.py\njustfile\n'
write_file "source/module.py" $'value = 1\n'
write_file "justfile" $'check:\n'
run_whitelist
assert_exit_code 0
end_test

begin_test "nesting goes several levels deep"
write_file ".file-whitelist" $'.file-whitelist\n.github/\n    workflows/\n        *.yml\n'
write_file ".github/workflows/check.yml" $'name: check\n'
run_whitelist
assert_exit_code 0
end_test

begin_test "a directory outside git is validated with find"
write_file ".file-whitelist" $'.file-whitelist\njustfile\n'
write_file "justfile" $'check:\n'
run_whitelist_without_git
assert_exit_code 0
end_test

begin_test "an unlisted file outside git is reported"
write_file ".file-whitelist" $'.file-whitelist\n'
write_file "stray.txt" $'text\n'
run_whitelist_without_git
assert_exit_and_stdout_contains 1 "stray.txt: not allowed by the whitelist"
end_test

begin_test "a nested unlisted file outside git is reported"
write_file ".file-whitelist" $'.file-whitelist\nsource/\n    *.py\n'
write_file "source/module.py" $'value = 1\n'
write_file "source/notes.txt" $'text\n'
run_whitelist_without_git
assert_exit_and_stdout_contains 1 "source/notes.txt: not allowed by the whitelist"
end_test

begin_test "use git ignore is refused outside a git repository"
write_file ".file-whitelist" $'.file-whitelist\n'
run_whitelist_without_git --use-git-ignore
assert_exit_and_stderr_contains 2 "--use-git-ignore needs a git repository"
end_test

write_three_depth_fixture() {
    write_file ".file-whitelist" $'.file-whitelist\nalpha/\n    .file-whitelist\n    *.py\n    beta/\n        .file-whitelist\n        *.txt\n'
    write_file "alpha/.file-whitelist" $'.file-whitelist\nkept.py\nbeta/\n    .file-whitelist\n    *.txt\n'
    write_file "alpha/beta/.file-whitelist" $'.file-whitelist\nnotes.txt\n'
    write_file "alpha/kept.py" $'value = 1\n'
    write_file "alpha/rejected.py" $'value = 1\n'
    write_file "alpha/beta/notes.txt" $'text\n'
    write_file "alpha/beta/stray.txt" $'text\n'
}

begin_test "a middle whitelist rejects its own stray with three in play"
write_three_depth_fixture
run_whitelist
assert_exit_and_stdout_contains 1 "alpha/rejected.py: not allowed by the whitelist"
end_test

begin_test "the deepest whitelist rejects its own stray with three in play"
write_three_depth_fixture
run_whitelist
assert_exit_and_stdout_contains 1 "alpha/beta/stray.txt: not allowed by the whitelist"
end_test

begin_test "a file allowed by every whitelist above it is not reported"
write_three_depth_fixture
run_whitelist
assert_exit_and_stdout_lacks 1 "alpha/kept.py"
end_test

begin_test "all three whitelists reject their own stray"
write_three_depth_fixture
run_whitelist
assert_exit_and_stdout_contains 1 "alpha/rejected.py: not allowed by the whitelist"
end_test

write_redundant_fixture() {
    write_file ".file-whitelist" $'.file-whitelist\n*.py\nmodule.py\n'
    write_file "module.py" $'value = 1\n'
}

begin_test "a rule covered by an earlier rule is reported as redundant"
write_redundant_fixture
run_whitelist
assert_exit_and_stdout_contains 1 ".file-whitelist:3: Rule is redundant."
end_test

begin_test "allow redundant suppresses a redundant rule"
write_redundant_fixture
run_whitelist --allow-redundant-rules
assert_exit_code 0
end_test

begin_test "allow zero match rules does not suppress a redundant rule"
write_redundant_fixture
run_whitelist --allow-zero-match-rules
assert_exit_and_stdout_contains 1 ".file-whitelist:3: Rule is redundant."
end_test

begin_test "a redundant rule is not reported as matching nothing"
write_redundant_fixture
run_whitelist
assert_exit_and_stdout_lacks 1 "matches nothing"
end_test

begin_test "allow redundant does not suppress a rule matching nothing"
write_file ".file-whitelist" $'.file-whitelist\njustfile\n'
run_whitelist --allow-redundant-rules
assert_exit_and_stdout_contains 1 ".file-whitelist:2: justfile matches nothing"
end_test

begin_test "init writes a whitelist the checker then accepts"
write_file "source/first.go" "package main"
write_file "source/second.go" "package main"
write_file "README.md" "readme"
run_whitelist_init
assert_exit_code 0
run_whitelist
assert_exit_code 0
end_test

begin_test "init refuses to overwrite an existing whitelist"
write_file ".file-whitelist" $'.file-whitelist\n'
write_file "README.md" "readme"
run_whitelist_init
assert_exit_and_stderr_contains 2 "a whitelist already exists"
end_test

begin_test "init lists the whitelist file itself"
write_file "README.md" "readme"
run_whitelist_init
assert_exit_and_generated_whitelist_contains 0 ".file-whitelist"
end_test

begin_test "init groups a repeated extension into an extension rule"
write_file "source/first.go" "package main"
write_file "source/second.go" "package main"
run_whitelist_init
assert_exit_and_generated_whitelist_contains 0 "*.go"
end_test

begin_test "init keeps a lone file under its exact name"
write_file "source/only.go" "package main"
write_file "source/notes.txt" "notes"
run_whitelist_init
assert_exit_and_generated_whitelist_contains 0 "only.go"
end_test

begin_test "init collapses a chain of single child directories"
write_file "source/main/java/App.java" "class App {}"
write_file "source/main/java/Other.java" "class Other {}"
run_whitelist_init
assert_exit_and_generated_whitelist_contains 0 "source/main/java/"
end_test

begin_test "init hoists a uniform extension to a recursive rule"
write_file "library/alpha/one.py" "pass"
write_file "library/alpha/two.py" "pass"
write_file "library/beta/three.py" "pass"
write_file "library/beta/four.py" "pass"
run_whitelist_init
assert_exit_and_generated_whitelist_contains 0 "**/*.py"
end_test

begin_test "init excludes ignored files when told to use the git ignore file"
write_file ".gitignore" $'build/\n'
write_file "build/artifact.o" "object"
write_file "README.md" "readme"
run_whitelist_init --use-git-ignore
assert_exit_and_generated_whitelist_lacks 0 "artifact.o"
end_test

begin_test "init covers ignored files when not told to use the git ignore file"
write_file ".gitignore" $'build/\n'
write_file "build/artifact.o" "object"
run_whitelist_init
assert_exit_and_generated_whitelist_contains 0 "artifact.o"
end_test

begin_test "init reports the rule and file counts"
write_file "source/first.go" "package main"
write_file "source/second.go" "package main"
run_whitelist_init
assert_exit_and_stderr_contains 0 "rules covering"
end_test

begin_test "init on a tree of many extensions still produces an accepted whitelist"
write_file "docs/guide.md" "guide"
write_file "docs/reference.md" "reference"
write_file "source/alpha/one.go" "package alpha"
write_file "source/alpha/two.go" "package alpha"
write_file "source/beta/config.yml" "key: value"
write_file "source/beta/schema.json" "{}"
write_file "scripts/build.sh" "true"
write_file "Makefile" "all:"
run_whitelist_init
assert_exit_code 0
run_whitelist
assert_exit_code 0
end_test

begin_test "every rule is credited when the last rule is the only one matching the last file"
write_file ".file-whitelist" $'.file-whitelist\nalpha.txt\nbeta.txt\ngamma.txt\ndelta.txt\nomega.txt\n'
write_file "alpha.txt" "a"
write_file "beta.txt" "b"
write_file "gamma.txt" "g"
write_file "delta.txt" "d"
write_file "omega.txt" "o"
run_whitelist
assert_exit_and_stdout_lacks 0 "matches nothing"
end_test

begin_test "a rule is still credited after every other rule already matched"
write_file ".file-whitelist" $'.file-whitelist\n*.txt\nlate.md\n'
write_file "early.txt" "e"
write_file "other.txt" "o"
write_file "late.md" "l"
run_whitelist
assert_exit_and_stdout_lacks 0 "late.md matches nothing"
end_test

begin_test "a single character wildcard matches one multi byte character"
write_file ".file-whitelist" $'.file-whitelist\nv?.py\n'
write_file "$(printf 'v\xc3\xa9.py')" "e"
run_whitelist
assert_exit_code 0
end_test

begin_test "a single character wildcard does not match two characters"
write_file ".file-whitelist" $'.file-whitelist\nv?.py\n'
write_file "v12.py" "v"
run_whitelist
assert_exit_and_stdout_contains 1 "v12.py: not allowed by the whitelist"
end_test

begin_test "a wildcard does not reach across a directory separator"
write_file ".file-whitelist" $'.file-whitelist\n*.py\n'
write_file "nested/deep.py" "d"
run_whitelist
assert_exit_and_stdout_contains 1 "nested/deep.py: not allowed by the whitelist"
end_test

begin_test "a recursive wildcard spans no directory at all"
write_file ".file-whitelist" $'.file-whitelist\nsource/**/*.py\n'
write_file "source/direct.py" "d"
run_whitelist
assert_exit_code 0
end_test

begin_test "a recursive wildcard spans several directories"
write_file ".file-whitelist" $'.file-whitelist\nsource/**/*.py\n'
write_file "source/one/two/three/deep.py" "d"
run_whitelist
assert_exit_code 0
end_test

begin_test "a trailing recursive wildcard needs at least one segment"
write_file ".file-whitelist" $'.file-whitelist\nsource/**\n'
write_file "source/one/two.py" "t"
write_file "source/direct.py" "d"
run_whitelist
assert_exit_code 0
end_test

begin_test "a recursive wildcard in the middle still anchors the file name"
write_file ".file-whitelist" $'.file-whitelist\nsource/**/expected.py\n'
write_file "source/one/unexpected.py" "u"
run_whitelist
assert_exit_and_stdout_contains 1 "source/one/unexpected.py: not allowed by the whitelist"
end_test

begin_test "the quiet option is no longer recognised"
write_file ".file-whitelist" $'.file-whitelist\n'
run_whitelist --quiet
assert_exit_and_stderr_contains 2 "unrecognised argument --quiet"
end_test

begin_test "a failing check still prints its findings and no summary"
write_file ".file-whitelist" $'.file-whitelist\n'
write_file "stray.txt" "s"
run_whitelist
assert_exit_and_stdout_contains 1 "stray.txt: not allowed by the whitelist"
if [[ -z $last_stderr ]]; then
    report_success
else
    report_failure "expected empty stderr"
fi
end_test

printf '\n%s passed, %s failed\n' "$tests_passed" "$tests_failed"
if (( tests_failed > 0 )); then
    exit 1
fi
exit 0
